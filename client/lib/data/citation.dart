import '../model/name.dart';
import '../model/paper.dart';
import 'identifiers.dart';
import 'settings.dart';

final _latin = RegExp(r'^[\x00-\u024F\s.\-]+$');

/// A compact reading list for notes. Keep even entries with no public link.
String markdownReadingList(Iterable<Paper> papers) {
  String escape(String text) => text
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAllMapped(RegExp(r'[\\\[\]*_\x60<>|]'), (m) => '\\${m[0]}');

  String entry(Paper paper) {
    final title = escape(paper.title.trim().isEmpty ? paper.id : paper.title);
    final link = PaperIdentifier.of(paper)?.link
        .toString()
        .replaceAll('(', '%28')
        .replaceAll(')', '%29');
    return [
      link == null ? title : '[$title]($link)',
      if (paper.authors.isNotEmpty) escape(paper.authorLine),
      if (paper.year case final year?) '$year',
    ].join(' · ');
  }

  return [for (final paper in papers) '- ${entry(paper)}'].join('\n');
}

String citationOf(Paper paper, CitationStyle style) => switch (style) {
  CitationStyle.bibtex => bibtexOf(paper),
  CitationStyle.gbt => gbtOf(paper),
  CitationStyle.apa => apaOf(paper),
};

String bibtexKeyOf(Paper paper) {
  final surname = paper.authors.isEmpty
      ? 'anon'
      : splitName(paper.authors.first).family;
  final word = paper.title
      .split(RegExp(r'[^A-Za-z0-9\u4e00-\u9fff]+'))
      .firstWhere((word) => word.length > 3, orElse: () => 'paper');
  return '$surname${paper.year ?? ''}$word'.toLowerCase().replaceAll(
    RegExp(r'[^a-z0-9\u4e00-\u9fff]'),
    '',
  );
}

/// The records of [papers] as one file, in which no two go by the same key.
String bibtexFile(Iterable<Paper> papers) {
  final used = <String, int>{};
  final out = StringBuffer();
  for (final paper in papers) {
    final key = bibtexKeyOf(paper);
    final times = used.update(key, (times) => times + 1, ifAbsent: () => 1);
    if (out.isNotEmpty) {
      out.writeln();
    }
    out.writeln(_entry(paper, times == 1 ? key : '$key-$times'));
  }
  return '$out';
}

String bibtexOf(Paper paper) => _entry(paper, bibtexKeyOf(paper));

/// [text] with what LaTeX would take for something else marked as text.
String _tex(String text) =>
    text.replaceAllMapped(RegExp(r'[&%#$_{}]'), (match) => '\\${match[0]}');

String _entry(Paper paper, String key) {
  final fields = <(String, String)>[
    ('title', '{${_tex(paper.title)}}'),
    if (paper.authors.isNotEmpty)
      ('author', paper.authors.map(_texName).map(_tex).join(' and ')),
    if (paper.year case final year?) ('year', '$year'),
    if (paper.venue.isNotEmpty)
      (
        switch (paper.kind) {
          PaperKind.conference => 'booktitle',
          PaperKind.article => 'journal',
          PaperKind.book => 'publisher',
          PaperKind.thesis => 'school',
          PaperKind.report => 'institution',
          _ => 'howpublished',
        },
        _tex(paper.venue),
      ),
    if (paper.volume.isNotEmpty) ('volume', paper.volume),
    if (paper.issue.isNotEmpty) ('number', paper.issue),
    if (paper.pagesRange.isNotEmpty)
      ('pages', paper.pagesRange.replaceAll('-', '--')),
    if (paper.doi.isNotEmpty) ('doi', paper.doi),
    if (paper.arxiv.isNotEmpty) ...[
      ('eprint', paper.arxiv),
      ('archivePrefix', 'arXiv'),
    ],
  ];
  final body = [for (final (name, value) in fields) '  $name = {$value}']
      .join(',\n');
  return '@${paper.kind.bibtex}{$key,\n$body\n}';
}

/// LaTeX takes the last word for the family name unless told otherwise.
String _texName(String name) => switch (splitName(name)) {
  (:final family, :final given, :final suffix) when suffix.isNotEmpty =>
    '$family, $suffix, ${given.join(' ')}',
  (:final family, :final given, suffix: _)
      when family.contains(' ') && !name.contains(',') =>
    '$family, ${given.join(' ')}',
  _ => name,
};

String _initials(List<String> given, String after) => given
    .where((word) => word.isNotEmpty)
    .map((word) => '${word[0].toUpperCase()}$after')
    .join(' ');

String gbtOf(Paper paper) {
  final latin = paper.authors.every(_latin.hasMatch);
  final names = [
    for (final author in paper.authors.take(3))
      if (_latin.hasMatch(author))
        switch (splitName(author)) {
          (:final family, :final given, :final suffix) => [
            family.toUpperCase(),
            if (given.isNotEmpty) _initials(given, ''),
            if (suffix.isNotEmpty) suffix,
          ].join(' '),
        }
      else
        author,
    if (paper.authors.length > 3) latin ? 'et al' : '等',
  ].join(', ');
  final mark = switch (paper.kind) {
    PaperKind.article => 'J',
    PaperKind.conference => 'C',
    PaperKind.preprint => 'EB/OL',
    PaperKind.thesis => 'D',
    PaperKind.book => 'M',
    PaperKind.report => 'R',
    PaperKind.manuscript => 'Z',
  };
  final proceedings =
      paper.kind == PaperKind.conference && paper.venue.isNotEmpty;
  final rest = [
    if (paper.venue.isNotEmpty && !proceedings) paper.venue,
    if (paper.year case final year?) '$year',
    if (paper.volume.isNotEmpty && paper.kind != PaperKind.conference)
      paper.issue.isEmpty ? paper.volume : '${paper.volume}(${paper.issue})',
  ].join(', ');
  return [
    if (names.isNotEmpty) '$names. ',
    '${paper.title}[$mark]',
    if (proceedings) '//${paper.venue}',
    if (proceedings && paper.volume.isNotEmpty)
      '${_latin.hasMatch(paper.venue) ? ': Vol. ' : '：卷 '}${paper.volume}',
    if (rest.isNotEmpty) '. $rest',
    if (paper.pagesRange.isNotEmpty) ': ${paper.pagesRange}',
    '.',
    if (paper.doi.isNotEmpty) ' DOI: ${paper.doi}.',
    if (paper.doi.isEmpty && paper.arxiv.isNotEmpty) ' arXiv: ${paper.arxiv}.',
  ].join();
}

String apaOf(Paper paper) {
  final names = [
    for (final author in paper.authors)
      if (_latin.hasMatch(author))
        switch (splitName(author)) {
          (:final family, :final given, :final suffix) => [
            family,
            // None for a group that signs as one.
            if (given.isNotEmpty) _initials(given, '.'),
            if (suffix.isNotEmpty) suffix,
          ].join(', '),
        }
      else
        author,
  ];
  final people = switch (names.length) {
    0 => '',
    1 => names.single,
    > 20 => '${names.take(19).join(', ')}, ... ${names.last}',
    _ => '${names.sublist(0, names.length - 1).join(', ')}, & ${names.last}',
  };
  return [
    if (people.isNotEmpty) people.endsWith('.') ? '$people ' : '$people. ',
    '(${paper.year ?? 'n.d.'}). ${paper.title}.',
    if (paper.venue.isNotEmpty) ' ${paper.venue}',
    if (paper.volume.isNotEmpty)
      ', ${paper.volume}${paper.issue.isEmpty ? '' : '(${paper.issue})'}',
    if (paper.pagesRange.isNotEmpty) ', ${paper.pagesRange}',
    if (paper.venue.isNotEmpty) '.',
    if (paper.doi.isNotEmpty)
      ' https://doi.org/${paper.doi}'
    else if (paper.arxiv.isNotEmpty)
      ' https://arxiv.org/abs/${paper.arxiv}',
  ].join();
}

/// An entry of a BibTeX file and the PDF it names. That is empty where it names
/// none, and as it stands there, so perhaps relative to the file.
typedef BibtexEntry = ({Paper paper, String pdf});

final _arxivNumber = RegExp(
  r'(?<![\d.])(\d{4}\.\d{4,5}|[a-z\-]+(\.[A-Z]{2})?/\d{7})(v\d+)?(?!\d)',
);
final _doiNumber = RegExp(r'10\.\d{4,9}/\S+');

/// Reads the entries of a BibTeX file. What it does not understand it leaves
/// out; an entry without a title is no entry.
List<BibtexEntry> parseBibtex(
  String source, {
  required String Function() newId,
}) {
  final entries = <BibtexEntry>[];
  final strings = <String, String>{};
  final entry = RegExp(r'@(\w+)\s*\{');
  var from = 0;
  while (true) {
    final start = entry.allMatches(source, from).firstOrNull;
    if (start == null) {
      return entries;
    }
    final end = _closing(source, start.end);
    from = end;
    final type = start.group(1)!.toLowerCase();
    if (const {'comment', 'preamble'}.contains(type)) {
      continue;
    }
    final fields = _fieldsOf(source.substring(start.end, end), strings);
    if (type == 'string') {
      strings.addAll(fields);
      continue;
    }
    final title = fields['title'] ?? '';
    if (title.isEmpty) {
      continue;
    }
    final arxiv = [
      fields['eprint'],
      for (final name in const ['note', 'journal', 'howpublished', 'url'])
        if (fields[name]?.toLowerCase().contains('arxiv') ?? false)
          fields[name],
    ].nonNulls.map(_arxivNumber.firstMatch).nonNulls.firstOrNull;
    entries.add((
      pdf: _pdfOf(fields['file'] ?? ''),
      paper: Paper(
        id: newId(),
        title: title,
        authors: [
          for (final name in (fields['author'] ?? '').split(
            RegExp(r'\s+and\s+'),
          ))
            if (name.trim().isNotEmpty) _readable(name.trim()),
        ],
        year: int.tryParse(
          RegExp(r'\d{4}')
                  .firstMatch(fields['year'] ?? fields['date'] ?? '')
                  ?.group(0) ??
              '',
        ),
        venue: [
          for (final name in const [
            'journal',
            'journaltitle',
            'booktitle',
            'school',
            'institution',
            'publisher',
            'howpublished',
          ])
            ?fields[name],
        ].firstWhere((value) => value.isNotEmpty, orElse: () => ''),
        kind: switch (type) {
          'inproceedings' ||
          'conference' ||
          'proceedings' => PaperKind.conference,
          'phdthesis' || 'mastersthesis' || 'thesis' => PaperKind.thesis,
          'book' || 'incollection' || 'inbook' => PaperKind.book,
          'techreport' || 'report' => PaperKind.report,
          'misc' || 'unpublished' || 'online' => PaperKind.preprint,
          _ => PaperKind.article,
        },
        volume: fields['volume'] ?? '',
        issue: fields['number'] ?? '',
        pagesRange: (fields['pages'] ?? '').replaceAll(RegExp('-+|–'), '-'),
        doi:
            _doiNumber
                .firstMatch(fields['doi'] ?? fields['url'] ?? '')
                ?.group(0) ??
            '',
        arxiv: arxiv?.group(0) ?? '',
        abstract: fields['abstract'] ?? '',
        tags: [
          for (final word in (fields['keywords'] ?? '').split(RegExp('[,;]')))
            if (word.trim().isNotEmpty) word.trim(),
        ],
        state: IndexState.noFile,
        addedAt: DateTime.now(),
      ),
    ));
  }
}

/// The path of the first PDF in a `file` field, which is a path as it is or
/// `name:path:type`, several of them apart by a semicolon.
String _pdfOf(String field) {
  for (final part in field.split(RegExp(r'(?<!\\);'))) {
    final pieces = part.split(RegExp(r'(?<!\\):'));
    final at = pieces.indexWhere(
      (piece) => piece.trim().toLowerCase().endsWith('.pdf'),
    );
    if (at == -1) {
      continue;
    }
    // The colon of a drive is no colon between two pieces.
    final drive = at > 0 ? pieces[at - 1].trim() : '';
    final path = RegExp(r'^[A-Za-z]$').hasMatch(drive)
        ? '$drive:${pieces[at]}'
        : pieces[at];
    return path.trim().replaceAllMapped(
      RegExp(r'\\([\\:;_&%#$ ])'),
      (match) => match[1]!,
    );
  }
  return '';
}

/// The index past the brace that closes the one before [from].
int _closing(String source, int from) {
  var depth = 1;
  for (var i = from; i < source.length; i++) {
    final char = source[i];
    if (char == r'\') {
      i++;
    } else if (char == '{') {
      depth++;
    } else if (char == '}' && --depth == 0) {
      return i;
    }
  }
  return source.length;
}

/// The fields in the [body] of an entry. A value without braces or quotes may
/// be the name of one of [strings].
Map<String, String> _fieldsOf(String body, Map<String, String> strings) {
  final fields = <String, String>{};
  final names = RegExp(r'([A-Za-z][\w\-]*)\s*=\s*');
  var from = 0;
  while (true) {
    final match = names.allMatches(body, from).firstOrNull;
    if (match == null) {
      return fields;
    }
    var end = match.end;
    String value;
    if (end < body.length && body[end] == '{') {
      final close = _closing(body, end + 1);
      value = body.substring(end + 1, close);
      end = close + 1;
    } else if (end < body.length && body[end] == '"') {
      var close = end + 1;
      var depth = 0;
      while (close < body.length && (body[close] != '"' || depth > 0)) {
        depth += switch (body[close]) {
          '{' => 1,
          '}' => -1,
          _ => 0,
        };
        close++;
      }
      value = body.substring(end + 1, close);
      end = close + 1;
    } else {
      final close = body.indexOf(',', end);
      value = body.substring(end, close == -1 ? body.length : close).trim();
      value = strings[value.toLowerCase()] ?? value;
      end = close == -1 ? body.length : close;
    }
    final name = match.group(1)!.toLowerCase();
    // A path is no text: it has its backslashes for itself.
    fields[name] = name == 'file' ? value.trim() : _plain(value);
    from = end;
    if (from >= body.length) {
      return fields;
    }
  }
}

const _accents = {
  '"a': 'ä', '"e': 'ë', '"i': 'ï', '"o': 'ö', '"u': 'ü', //
  '"A': 'Ä', '"O': 'Ö', '"U': 'Ü',
  "'a": 'á', "'e": 'é', "'i": 'í', "'o": 'ó', "'u": 'ú', "'y": 'ý',
  "'c": 'ć', "'n": 'ń', "'s": 'ś', "'z": 'ź',
  "'A": 'Á', "'E": 'É', "'I": 'Í', "'O": 'Ó', "'U": 'Ú', "'S": 'Ś',
  '`a': 'à', '`e': 'è', '`i': 'ì', '`o': 'ò', '`u': 'ù',
  '^a': 'â', '^e': 'ê', '^i': 'î', '^o': 'ô', '^u': 'û',
  '~a': 'ã', '~n': 'ñ', '~o': 'õ', '.z': 'ż',
  'cc': 'ç', 'cC': 'Ç', 'cs': 'ş', 'cS': 'Ş', 'ka': 'ą', 'ke': 'ę',
  'ug': 'ğ', 'ua': 'ă', 'Ho': 'ő', 'Hu': 'ű',
  'vc': 'č', 'vC': 'Č', 've': 'ě', 'vn': 'ň', 'vr': 'ř', 'vs': 'š',
  'vS': 'Š', 'vz': 'ž', 'vZ': 'Ž',
};

const _letters = {
  'ss': 'ß', 'ae': 'æ', 'AE': 'Æ', 'oe': 'œ', 'OE': 'Œ', //
  'aa': 'å', 'AA': 'Å', 'o': 'ø', 'O': 'Ø', 'l': 'ł', 'L': 'Ł',
  'i': 'i', 'j': 'j',
};

String _plain(String value) => value
    // Braces meant as such, kept apart from those that only hold together.
    .replaceAll(r'\{', '\u{E000}')
    .replaceAll(r'\}', '\u{E001}')
    .replaceAllMapped(
      RegExp(r'\\(ss|ae|AE|oe|OE|aa|AA|[oOlLij])(?![A-Za-z])\s*'),
      (match) => _letters[match.group(1)]!,
    )
    .replaceAllMapped(
      RegExp(r'''\\(?:(["'`^~.])\s*\{?|([cvuHk])(?:\s*\{|\s+))([A-Za-z])\}?'''),
      (match) => _accents['${match[1] ?? match[2]}${match[3]}'] ?? match[3]!,
    )
    .replaceAll(RegExp(r'\\(?=[&%_#$])'), '')
    .replaceAll(RegExp(r'\\[a-zA-Z]+\s*'), '')
    .replaceAll(RegExp(r'[{}]'), '')
    .replaceAll('\u{E000}', '{')
    .replaceAll('\u{E001}', '}')
    .replaceAll('~', ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// "Lin, Mei" as "Mei Lin".
String _readable(String name) => switch (name.split(',')) {
  [final family, final suffix, final given] =>
    '${given.trim()} ${family.trim()} ${suffix.trim()}',
  [final family, final given] => '${given.trim()} ${family.trim()}'.trim(),
  _ => name,
};
