/// Finds a sentence in the text of a page.
///
/// Text drawn from a PDF breaks lines where the page does, hyphenates words
/// and writes some letters as ligatures, none of which a quote carries. Both
/// sides are compared without all that and the find is mapped back. Of several
/// finds it is the one closest to [near], a place in [text], or else the first.
({int start, int end})? locateQuote(String text, String quote, {int? near}) {
  final page = _fold(text);
  final wanted = _fold(quote).text;
  if (wanted.isEmpty) {
    return null;
  }
  var at = page.text.indexOf(wanted);
  if (at >= 0) {
    if (near != null) {
      int off(int place) => (page.at[place] - near).abs();
      for (
        var next = page.text.indexOf(wanted, at + 1);
        next >= 0 && off(next) < off(at);
        next = page.text.indexOf(wanted, next + 1)
      ) {
        at = next;
      }
    }
    return page.range(at, at + wanted.length);
  }
  // A quote whose middle reads otherwise in the file, such as over a formula,
  // still stands between its first and its last words.
  const edge = 28;
  if (wanted.length < edge * 2) {
    return null;
  }
  final head = page.text.indexOf(wanted.substring(0, edge));
  if (head < 0) {
    return null;
  }
  final tail = page.text.indexOf(
    wanted.substring(wanted.length - edge),
    head + edge,
  );
  final length = tail + edge - head;
  return tail >= 0 && length < wanted.length * 1.5
      ? page.range(head, tail + edge)
      : page.range(head, head + edge);
}

class _Folded {
  const _Folded(this.text, this.at);

  final String text;

  /// The place in the source of each unit of [text].
  final List<int> at;

  ({int start, int end}) range(int start, int end) =>
      (start: at[start], end: at[end - 1] + 1);
}

/// Letters that a file may hold as one sign, and quotes of either shape. The
/// first ones are not in Unicode: some fonts keep a ligature in the place of
/// a sign or of nothing, and say so nowhere.
const _joined = {
  0x1B: 'ff',
  0x1C: 'fi',
  0x1D: 'fl',
  0x1E: 'ffi',
  0x1F: 'ffl',
  0x8E: 'fi',
  0x8F: 'fl',
  0xA6: 'fi',
  0xA7: 'fl',
  0xA8: 'ff',
  0xA9: 'ffi',
  0xFB00: 'ff',
  0xFB01: 'fi',
  0xFB02: 'fl',
  0xFB03: 'ffi',
  0xFB04: 'ffl',
  0xFB05: 'st',
  0xFB06: 'st',
  0x2018: "'",
  0x2019: "'",
  0x201C: '"',
  0x201D: '"',
};

/// Spaces, breaks, hyphens and minus signs of any kind, and the marks PDFium
/// puts where a word was hyphenated.
bool _isDropped(int unit) =>
    unit <= 0x20 ||
    unit == 0x2D ||
    unit == 0x80 ||
    unit == 0xA0 ||
    unit == 0xA1 ||
    unit == 0xAD ||
    (unit >= 0x2000 && unit <= 0x2015) ||
    unit == 0x2028 ||
    unit == 0x2029 ||
    unit == 0x202F ||
    unit == 0x205F ||
    unit == 0x2212 ||
    unit == 0x3000 ||
    unit >= 0xFFFE ||
    unit == 0xFEFF;

_Folded _fold(String source) {
  final text = StringBuffer();
  final at = <int>[];
  for (var i = 0; i < source.length; i++) {
    final unit = source.codeUnitAt(i);
    final joined = _joined[unit];
    if (joined == null && _isDropped(unit)) {
      continue;
    }
    final folded = joined ?? source[i].toLowerCase();
    text.write(folded);
    for (var k = 0; k < folded.length; k++) {
      at.add(i);
    }
  }
  return _Folded(text.toString(), at);
}

const _marks = '.,;:!?()[]{}<>"\'“”‘’«»…·，。；：！？（）【】《》、';

/// What [text] has between [start] and [end] without the punctuation around it,
/// or the whole of that where it is nothing else.
({int start, int end}) trimMarks(String text, int start, int end) {
  var from = start;
  var to = end;
  while (from < to && _marks.contains(text[from])) {
    from++;
  }
  while (to > from && _marks.contains(text[to - 1])) {
    to--;
  }
  return from < to ? (start: from, end: to) : (start: start, end: end);
}

/// Whether a character belongs to a script that puts no spaces between words.
bool _runsOn(int unit) =>
    (unit >= 0x3040 && unit <= 0x30FF) ||
    (unit >= 0x3400 && unit <= 0x9FFF) ||
    (unit >= 0xF900 && unit <= 0xFAFF) ||
    (unit >= 0xD800 && unit <= 0xDFFF);

/// The word [text] has at [index], looked for between [start] and [end].
/// Chinese and Japanese have no spaces to tell a word by, so there it is all
/// that stands between two marks or between that and words of another script.
({int start, int end}) wordAround(String text, int index, int start, int end) {
  final runsOn = _runsOn(text.codeUnitAt(index));
  bool isPart(int at) {
    final unit = text.codeUnitAt(at);
    return unit > 0x20 &&
        _runsOn(unit) == runsOn &&
        !(unit > 0xFF && _marks.contains(text[at]));
  }

  var from = index;
  while (from > start && isPart(from - 1)) {
    from--;
  }
  var to = index + 1;
  while (to < end && isPart(to)) {
    to++;
  }
  return trimMarks(text, from, to);
}
