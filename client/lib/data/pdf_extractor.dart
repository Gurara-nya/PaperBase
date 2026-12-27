import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../model/model.dart';
import 'pdf_source.dart';
import 'quotes.dart';
import 'store.dart';

typedef PdfPagesReader =
    Future<List<String>> Function(Paper paper, LibraryStore store);

/// Formats per-page plain text in the `=== 第 N 页 ===` layout used under
/// `index/text/<id>.txt`.
String formatPagesText(List<String> pages) {
  final out = StringBuffer();
  for (final (index, text) in pages.indexed) {
    out
      ..writeln('=== 第 ${index + 1} 页 ===')
      ..writeln(text.trimRight());
  }
  return out.toString();
}

/// Splits `index/text/<id>.txt` back into 0-indexed page strings (page 1 first).
List<String> parsePagesText(String raw) {
  final marker = RegExp(r'^=== 第 (\d+) 页 ===\r?$', multiLine: true);
  final matches = marker.allMatches(raw).toList();
  if (matches.isEmpty) {
    return raw.trim().isEmpty ? const [] : [raw];
  }
  final pages = <String>[];
  for (var i = 0; i < matches.length; i++) {
    final start = matches[i].end;
    final end = i + 1 < matches.length ? matches[i + 1].start : raw.length;
    var slice = raw.substring(start, end);
    if (slice.startsWith('\r\n')) {
      slice = slice.substring(2);
    } else if (slice.startsWith('\n')) {
      slice = slice.substring(1);
    }
    // NAS snapshots can omit pages without text. Preserve physical page numbers.
    final number = int.tryParse(matches[i].group(1)!);
    if (number == null || number <= pages.length || number > 100000) {
      return const [];
    }
    while (pages.length < number - 1) {
      pages.add('');
    }
    pages.add(slice.trimRight());
  }
  return pages;
}

File textCacheFile(LibraryStore store, String paperId) =>
    File(p.join(store.root.path, 'index', 'text', '$paperId.txt'));

/// Reads cached `index/text/<id>.txt` or extracts page text directly from the
/// PDF and caches it on disk.
Future<List<String>?> loadOrExtractPages(
  Paper paper,
  LibraryStore store, {
  PdfPagesReader? reader,
  bool forceExtract = false,
}) async {
  final cache = textCacheFile(store, paper.id);
  if (!forceExtract && await cache.exists()) {
    try {
      final pages = parsePagesText(await cache.readAsString());
      if (pages.any((page) => page.trim().isNotEmpty)) {
        return pages;
      }
    } on FileSystemException {
      // Re-extract below.
    }
  }
  if (!paper.hasFile) {
    return null;
  }
  if (!paper.file.startsWith('asset:')) {
    final path = pdfPathOf(paper, store);
    if (path == null || !await File(path).exists()) {
      return null;
    }
  }
  final List<String> pages;
  try {
    pages = await (reader ?? _pdfrxReader)(paper, store);
  } on Object {
    return null;
  }
  if (pages.isNotEmpty && !paper.file.startsWith('asset:')) {
    try {
      await cache.parent.create(recursive: true);
      final tmp = File('${cache.path}.tmp');
      await tmp.writeAsString(formatPagesText(pages), flush: true);
      await tmp.rename(cache.path);
    } on FileSystemException {
      // Still usable in memory.
    }
  }
  return pages;
}

Future<List<String>> _pdfrxReader(Paper paper, LibraryStore store) async {
  final doc = await openPdfOf(paper, store);
  try {
    final pages = <String>[];
    for (final page in doc.pages) {
      final text = await page.loadStructuredText();
      pages.add(text.fullText);
    }
    return pages;
  } finally {
    await doc.dispose();
  }
}

/// Checks that [quote] really stands on a single page of [pages], correcting
/// off-by-one page numbers and rejecting fabricated sentences.
({int page, String quote})? verifyQuoteOnPages(
  List<String> pages,
  String quote,
  int suggestedPage,
) {
  final cleaned = quote.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (cleaned.length < 10 || pages.isEmpty) {
    return null;
  }
  final candidates = <int>[
    if (suggestedPage >= 1 && suggestedPage <= pages.length) suggestedPage,
    if (suggestedPage - 1 >= 1 && suggestedPage - 1 <= pages.length)
      suggestedPage - 1,
    if (suggestedPage + 1 >= 1 && suggestedPage + 1 <= pages.length)
      suggestedPage + 1,
    for (var p = 1; p <= pages.length; p++)
      if ((p - suggestedPage).abs() > 1) p,
  ];
  for (final pageNumber in candidates) {
    final pageText = pages[pageNumber - 1];
    final found = locateQuote(pageText, cleaned);
    if (found == null) {
      continue;
    }
    final span = found.end - found.start;
    if (span >= cleaned.length * 0.75) {
      return (page: pageNumber, quote: cleaned);
    }
  }
  return null;
}

/// Finds sentences in [pages] that cite other papers already in the library.
List<Mention> detectMentionsInPages(
  Paper current,
  List<String> pages,
  Iterable<Paper> works,
) {
  final others = [
    for (final other in works)
      if (other.id != current.id && other.kind != PaperKind.manuscript) other,
  ];
  if (others.isEmpty || pages.isEmpty) {
    return const [];
  }
  final mentions = <Mention>[];
  final seen = <String>{};
  for (final (index, pageText) in pages.indexed) {
    if (pageText.trim().isEmpty) {
      continue;
    }
    final pageNumber = index + 1;
    final lower = pageText.toLowerCase();
    final sentences = _splitSentences(pageText);
    for (final other in others) {
      if (seen.contains(other.id)) {
        continue;
      }
      final doi = other.doi.trim().toLowerCase();
      final arxiv = other.arxiv.split('v').first.trim().toLowerCase();
      final surname = other.authors.isEmpty
          ? ''
          : splitName(other.authors.first).family.trim();
      final year = other.year?.toString() ?? '';

      String? hitSentence;
      if (doi.length >= 8 && lower.contains(doi)) {
        hitSentence = sentences.firstWhere(
          (s) => s.toLowerCase().contains(doi),
          orElse: () => '',
        );
      }
      if ((hitSentence == null || hitSentence.isEmpty) &&
          arxiv.length >= 7 &&
          lower.contains(arxiv)) {
        hitSentence = sentences.firstWhere(
          (s) => s.toLowerCase().contains(arxiv),
          orElse: () => '',
        );
      }
      if ((hitSentence == null || hitSentence.isEmpty) &&
          surname.length >= 2 &&
          year.length == 4 &&
          lower.contains(surname.toLowerCase()) &&
          lower.contains(year)) {
        final pattern = RegExp(
          '\\b${RegExp.escape(surname)}\\b.{0,45}\\b$year\\b',
          caseSensitive: false,
        );
        for (final sentence in sentences) {
          if (pattern.hasMatch(sentence)) {
            hitSentence = sentence;
            break;
          }
        }
      }
      if (hitSentence != null && hitSentence.length >= 16) {
        final normalized = hitSentence.replaceAll(RegExp(r'\s+'), ' ').trim();
        final trimmed = normalized.length > 260
            ? normalized.substring(0, 260).trim()
            : normalized;
        if (locateQuote(pageText, trimmed) != null) {
          seen.add(other.id);
          mentions.add(
            Mention(paperId: other.id, quote: trimmed, page: pageNumber),
          );
        }
      }
    }
  }
  return mentions;
}

final _abbrevDot = RegExp(
  r'\b(et\s+al|Fig|Figs|Eq|Eqs|Ref|Refs|Vol|No|Dr|Prof|cf|vs|e\.g|i\.e)\.\s+',
  caseSensitive: false,
);

List<String> _splitSentences(String pageText) {
  final collapsed = pageText
      .replaceAll(RegExp(r'-\r?\n\s*'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (collapsed.isEmpty) {
    return const [];
  }
  const guard = '\u0000';
  final shielded = collapsed.replaceAllMapped(
    _abbrevDot,
    (match) => '${match.group(1)}.$guard',
  );
  return [
    for (final part in shielded.split(RegExp(r'(?<=[.!?。！？])\s+')))
      if (part.trim().length >= 12) part.replaceAll(guard, ' ').trim(),
  ];
}

/// Formats `KnowledgeBase` with one JSON object per line, matching
/// `docs/backend.md` Section 2 so line-oriented tools can search it directly.
String encodeKnowledgeJson(KnowledgeBase base) {
  final out = StringBuffer('{\n');
  final sections = <(String, List<Json>)>[
    ('items', [for (final item in base.items) item.toJson()]),
    ('concepts', [for (final concept in base.concepts) concept.toJson()]),
    ('links', [for (final link in base.links) link.toJson()]),
    ('claims', [for (final claim in base.claims) claim.toJson()]),
    ('ties', [for (final tie in base.ties) tie.toJson()]),
  ];
  for (final (sIdx, (name, rows)) in sections.indexed) {
    final comma = sIdx < sections.length - 1 ? ',' : '';
    if (rows.isEmpty) {
      out.writeln('  "$name": []$comma');
      continue;
    }
    out.writeln('  "$name": [');
    for (final (rIdx, row) in rows.indexed) {
      final tail = rIdx < rows.length - 1 ? ',' : '';
      out.writeln('    ${_compactJson(row)}$tail');
    }
    out.writeln('  ]$comma');
  }
  out.write('}\n');
  return out.toString();
}

String _compactJson(Json row) =>
    // Standard single-line JSON encoding per record.
    Uri.decodeFull('').isEmpty ? _encodeOneLine(row) : '';

String _encodeOneLine(Object? value) {
  if (value == null) return 'null';
  if (value is bool || value is num) return '$value';
  if (value is String) {
    final escaped = value
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t');
    return '"$escaped"';
  }
  if (value is List) {
    return '[${[for (final v in value) _encodeOneLine(v)].join(', ')}]';
  }
  if (value is Map) {
    return '{${[for (final e in value.entries) '${_encodeOneLine('${e.key}')}: ${_encodeOneLine(e.value)}'].join(', ')}}';
  }
  return '"$value"';
}
