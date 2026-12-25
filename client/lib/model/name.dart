/// The parts of a person's name, however it is written: "Mei Lin", "Lin, Mei",
/// "Giuseppe D. Di Martino", "Gabriel Surina III". A name of one word, or one in
/// Chinese characters, is all family name. What stands in brackets, as in "Shani
/// Ben-Basat (Sisi)", is another name for the same person and left out.
typedef PersonName = ({String family, List<String> given, String suffix});

const _suffixes = {'jr', 'sr', 'ii', 'iii', 'iv'};

/// Words that open a family name rather than close the given ones.
const _particles = {
  'da', 'de', 'del', 'della', 'den', 'der', 'di', 'dos', 'du', 'la', 'ten', //
  'ter', 'van', 'von', 'zu',
};

final _blank = RegExp(r'\s+');
final _aside = RegExp(r'\s*[(（][^()（）]*[)）]');

PersonName splitName(String name) {
  final bare = name.replaceAll(_aside, '');
  var words = <String>[
    for (final word
        in (bare.trim().isEmpty ? name : bare)
            .replaceAll(',', ' , ')
            .trim()
            .split(_blank))
      if (word.isNotEmpty) word,
  ];
  var suffix = '';
  for (final (at, word) in words.indexed) {
    if (at > 0 && _suffixes.contains(word.toLowerCase().replaceAll('.', ''))) {
      suffix = word;
      words = [...words.take(at), ...words.skip(at + 1)];
      break;
    }
  }
  final comma = words.indexOf(',');
  if (comma >= 0) {
    final family = words.take(comma).join(' ');
    final given = [
      for (final word in words.skip(comma + 1))
        if (word != ',') ...word.split('-'),
    ];
    // Only the suffix was set off by it, as in "Martin King, Jr.".
    if (given.isNotEmpty || suffix.isEmpty) {
      return (family: family, given: given, suffix: suffix);
    }
    words = words.take(comma).toList();
  }
  if (words.isEmpty) {
    return (family: '', given: const [], suffix: '');
  }
  var from = words.length - 1;
  while (from > 1 && _particles.contains(words[from - 1].toLowerCase())) {
    from--;
  }
  return (
    family: words.skip(from).join(' '),
    given: words.take(from).toList(),
    suffix: suffix,
  );
}
