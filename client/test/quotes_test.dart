import 'package:flutter_test/flutter_test.dart';
import 'package:paper_base/data/quotes.dart';

String? _found(String text, String quote, {int? near}) {
  final place = locateQuote(text, quote, near: near);
  return place == null ? null : text.substring(place.start, place.end);
}

void main() {
  group('locateQuote', () {
    test('finds a sentence as it stands', () {
      expect(_found('One. Two words. Three.', 'Two words.'), 'Two words.');
      expect(_found('One.', 'Two'), isNull);
      expect(_found('One.', '  '), isNull);
    });

    test('sees past line breaks, hyphens, ligatures and curly quotes', () {
      expect(
        _found(
          'We find that the re-\r\ntrieval of ﬁne passages\nis “hard” here.',
          'the retrieval of fine passages is "hard"',
        ),
        'the re-\r\ntrieval of ﬁne passages\nis “hard”',
      );
      // PDFium leaves such a mark where a word was hyphenated.
      expect(_found('evi\uFFFEdence', 'evidence'), 'evi\uFFFEdence');
      expect(_found('论断\u3000需要　证据', '论断需要证据'), '论断\u3000需要　证据');
    });

    test('reads ligatures that a font hides in other signs', () {
      for (final (page, quote) in [
        ('the paraf\x8En \x8Fame', 'the paraffin flame'),
        ('coe\x1Ecient of the \x1Duid', 'coefficient of the fluid'),
        ('plain para©n, ¦ring and oxidizer §ow', 'plain paraffin, firing'),
        ('di¨erent \x80 but close', 'different but'),
      ]) {
        expect(_found(page, quote), isNotNull, reason: quote);
      }
      // What a sign stands for elsewhere is still found as itself.
      expect(_found('see § 3 of it', '§ 3'), '§ 3');
    });

    test('takes the one closest to a place', () {
      const text = 'a word, then a word, then a word';
      int? at(int near) => locateQuote(text, 'word', near: near)?.start;
      expect(locateQuote(text, 'word')?.start, 2);
      expect(at(0), 2);
      expect(at(15), 15);
      expect(at(16), 15);
      expect(at(100), 28);
    });

    test('finds a sentence whose middle reads otherwise in the file', () {
      const quote =
          'The recall of the method is given by the ratio R = a / b '
          'over all of the questions in the set.';
      final text =
          'Before. ${quote.replaceFirst('R = a / b', 'R\u0001a\u0001b')} After.';
      final found = _found(text, quote)!;
      expect(found, startsWith('The recall'));
      expect(found, endsWith('in the set.'));
      // Only its beginning is there.
      expect(
        _found('${quote.substring(0, 60)} and so on', quote),
        startsWith('The recall of the method is'),
      );
    });
  });

  group('trimMarks', () {
    String trimmed(String text, [int from = 0]) {
      final place = trimMarks(text, from, text.length);
      return text.substring(place.start, place.end);
    }

    test('leaves the punctuation around a stretch out', () {
      expect(trimmed('sections.'), 'sections');
      expect(trimmed('(see “this”),'), 'see “this');
      expect(trimmed('《论文》。'), '论文');
      expect(trimmed('e.g. U.S.', 5), 'U.S');
    });

    test('keeps a stretch that is nothing else', () {
      expect(trimmed('...'), '...');
      expect(trimMarks('ab', 1, 1), (start: 1, end: 1));
    });
  });

  group('wordAround', () {
    String wordAt(String text, String part, [int from = 0, int? to]) {
      final place = wordAround(
        text,
        text.indexOf(part),
        from,
        to ?? text.length,
      );
      return text.substring(place.start, place.end);
    }

    test('takes a word without the marks around it', () {
      expect(wordAt('“recall.”', 'c'), 'recall');
      expect(wordAt('state-of-the-art,', 'of'), 'state-of-the-art');
      expect(wordAt('(e.g. this)', 'e.g', 0, 5), 'e.g');
    });

    test('goes no farther than where it may look', () {
      expect(wordAt('one two\nthree', 'two'), 'two');
      expect(wordAt('onetwothree', 'two', 3, 6), 'two');
    });

    test('takes what stands between two marks where nothing parts words', () {
      const text = '论文库给出证据，而开放网络没有。';
      expect(wordAt(text, '证'), '论文库给出证据');
      expect(wordAt(text, '网'), '而开放网络没有');
      expect(wordAt('これは論文です。', '論'), 'これは論文です');
    });

    test('tells words of another script apart', () {
      const text = '用BERT编码，再用RAG。';
      expect(wordAt(text, 'E'), 'BERT');
      expect(wordAt(text, '编'), '编码');
      expect(wordAt(text, 'A'), 'RAG');
      expect(wordAt('한국어 문서', '국', 0, 3), '한국어');
    });

    test('gives a mark itself where there is nothing else', () {
      expect(wordAt('——', '—'), '——');
      expect(wordAt('，', '，'), '，');
    });
  });
}
