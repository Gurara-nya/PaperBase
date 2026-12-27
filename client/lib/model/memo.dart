import 'package:flutter/foundation.dart';

import '../data/tex_syntax.dart'
    show inlineDollarPattern, inlineParenthesisPattern;
import 'json.dart';
import 'knowledge.dart';
import 'paper.dart';

// The first group is a real marker. Match literal runs as a whole before
// looking inside them, so editing a reference cannot change a code example,
// equation index, or numbered Markdown link.
final _memoTokens = RegExp(
  r'\[(\d{1,6})\](?!\()'
  r'|^[ \t]*(`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]*\2[^\n]*|(?![\s\S]))'
  r'|`[^`\n]*`|\$\$[\s\S]*?\$\$|\\\[[\s\S]*?\\\]'
  r'|\\begin\{([a-zA-Z]+\*?)\}[\s\S]*?\\end\{\3\}'
  '|$inlineDollarPattern|$inlineParenthesisPattern',
  multiLine: true,
);

Iterable<RegExpMatch> memoReferences(String text) =>
    _memoTokens.allMatches(text).where((m) => m[1] != null);

String _removeReferences(String text, Set<int> numbers) =>
    text.replaceAllMapped(
      _memoTokens,
      (m) => m[1] != null && numbers.contains(int.parse(m[1]!)) ? '' : m[0]!,
    );

/// The link and its human-readable snapshot travel together. The original
/// quote stays readable even if the paper is removed or a PDF is replaced.
@immutable
class MemoSource {
  const MemoSource({
    required this.paperId,
    required this.title,
    this.author = '',
    this.year,
    this.doi = '',
    this.arxiv = '',
    this.page,
    this.quote = '',
    this.at,
    this.section = '',
    this.highlightId = '',
    this.annotation = '',
    this.color,
    this.number = 0,
    this.previousIds = const [],
  });

  factory MemoSource.paper(Paper paper, {int? page}) => MemoSource(
    paperId: paper.id,
    title: paper.title,
    author: paper.authorLine,
    year: paper.year,
    doi: paper.doi,
    arxiv: paper.arxiv,
    page: page,
  );

  factory MemoSource.passage(
    Passage passage,
    Paper? paper, {
    Highlight? mark,
  }) => MemoSource(
    paperId: passage.paperId,
    title: paper?.title ?? passage.paperId,
    author: paper?.authorLine ?? '',
    year: paper?.year,
    doi: paper?.doi ?? '',
    arxiv: paper?.arxiv ?? '',
    page: passage.page,
    quote: passage.quote,
    at: passage.at,
    section: passage.section,
    highlightId: mark?.id ?? '',
    annotation: mark?.note ?? '',
    color: mark?.color,
  );

  factory MemoSource.highlight(Highlight mark, Paper? paper) =>
      MemoSource.passage(mark.passage, paper, mark: mark);

  factory MemoSource.fromJson(Json json) => MemoSource(
    paperId: json.str('paperId'),
    title: json.str('title'),
    author: json.str('author'),
    year: json.numeric('year')?.toInt(),
    doi: json.str('doi'),
    arxiv: json.str('arxiv'),
    page: json.integer('page') > 0 ? json.integer('page') : null,
    quote: json.str('quote'),
    at: json.numeric('at')?.toInt(),
    section: json.str('section'),
    highlightId: json.str('highlightId'),
    annotation: json.str('annotation'),
    color: json.numeric('color')?.toInt(),
    number: json.integer('number'),
    previousIds: json.strings('previousIds'),
  );

  final String paperId;
  final String title;
  final String author;
  final int? year;
  final String doi;
  final String arxiv;
  final int? page;
  final String quote;
  final int? at;
  final String section;
  final String highlightId;
  final String annotation;
  final int? color;
  final int number;
  final List<String> previousIds;

  String get marker => '[$number]';
  String get caption => [
    if (author.isNotEmpty) author,
    if (year != null) '$year',
    if (page != null) '第 $page 页',
    if (section.isNotEmpty) section,
  ].join(' · ');

  Passage get passage => Passage(
    paperId: paperId,
    page: page ?? 1,
    quote: quote,
    section: section,
    at: at,
  );

  bool sameLocation(MemoSource other) =>
      paperId == other.paperId &&
      (highlightId.isNotEmpty && highlightId == other.highlightId ||
          page == other.page &&
              quote == other.quote &&
              at == other.at &&
              highlightId == other.highlightId);

  MemoSource copyWith({
    int? number,
    String? paperId,
    List<String>? previousIds,
  }) => MemoSource(
    number: number ?? this.number,
    paperId: paperId ?? this.paperId,
    title: title,
    author: author,
    year: year,
    doi: doi,
    arxiv: arxiv,
    page: page,
    quote: quote,
    section: section,
    at: at,
    highlightId: highlightId,
    annotation: annotation,
    color: color,
    previousIds: previousIds ?? this.previousIds,
  );

  Json toJson() => {
    'number': number,
    'paperId': paperId,
    'title': title,
    'author': author,
    'year': ?year,
    if (doi.isNotEmpty) 'doi': doi,
    if (arxiv.isNotEmpty) 'arxiv': arxiv,
    'page': ?page,
    if (quote.isNotEmpty) 'quote': quote,
    'at': ?at,
    if (section.isNotEmpty) 'section': section,
    if (highlightId.isNotEmpty) 'highlightId': highlightId,
    if (annotation.isNotEmpty) 'annotation': annotation,
    'color': ?color,
    if (previousIds.isNotEmpty) 'previousIds': previousIds,
  };
}

extension HighlightPassage on Highlight {
  Passage get passage =>
      Passage(paperId: paperId, page: page, quote: quote, at: at);
}

/// A free-standing notebook entry. A citation number belongs to the entry,
/// never to a list position, and isn't recycled after a source is removed.
@immutable
class Memo {
  const Memo({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.title = '',
    this.body = '',
    this.pinned = false,
    this.sources = const [],
    this.nextNumber = 1,
  });

  factory Memo.empty(String id) {
    final now = DateTime.now().toUtc();
    return Memo(id: id, createdAt: now, updatedAt: now);
  }

  factory Memo.fromJson(Json json) {
    final created =
        json.time('createdAt') ?? DateTime.fromMillisecondsSinceEpoch(0);
    final sources = json.list('sources', MemoSource.fromJson);
    final seen = <int>{};
    return Memo(
      id: json.str('id'),
      createdAt: created,
      updatedAt: json.time('updatedAt') ?? created,
      title: json.str('title'),
      body: json.str('body'),
      pinned: json.flag('pinned'),
      sources: [
        for (final s in sources)
          if (s.paperId.isNotEmpty && s.number > 0 && seen.add(s.number)) s,
      ],
      nextNumber: json.integer('nextNumber', 1),
    );
  }

  final String id;
  final String title;
  final String body;
  final bool pinned;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<MemoSource> sources;
  final int nextNumber;

  bool get isEmpty =>
      title.trim().isEmpty && body.trim().isEmpty && sources.isEmpty;
  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    final first = _prose.split('\n').first;
    return first.isNotEmpty ? first : sources.firstOrNull?.title ?? '未命名笔记';
  }

  String get _prose => sources.isEmpty
      ? body.trim()
      : _removeReferences(body, {for (final s in sources) s.number}).trim();

  String get excerpt {
    final text = _prose;
    if (title.trim().isNotEmpty && text.isNotEmpty) return text;
    final rest = text.split('\n').skip(1).join(' ').trim();
    if (rest.isNotEmpty) return rest;
    final s = sources.firstOrNull;
    if (s == null) return '';
    if (s.annotation.isNotEmpty) return s.annotation;
    if (s.quote.isNotEmpty) return s.quote;
    return s.caption;
  }

  Memo copyWith({
    String? id,
    String? title,
    String? body,
    bool? pinned,
    DateTime? updatedAt,
    List<MemoSource>? sources,
    int? nextNumber,
  }) => Memo(
    id: id ?? this.id,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    title: title ?? this.title,
    body: body ?? this.body,
    pinned: pinned ?? this.pinned,
    sources: sources ?? this.sources,
    nextNumber: nextNumber ?? this.nextNumber,
  );

  /// Returns the sources in insertion order, including reused references.
  (Memo, List<MemoSource>) attach(Iterable<MemoSource> input) {
    final items = [...sources];
    final inserted = <MemoSource>[];
    var next = nextNumber < 1 ? 1 : nextNumber;
    for (final saved in sources) {
      if (saved.number >= next) next = saved.number + 1;
    }
    // Existing bracketed text (e.g. a copied reference) cannot acquire a
    // different meaning just because a new source is inserted later.
    final reserved = {for (final m in memoReferences(body)) int.parse(m[1]!)};
    for (final s in input) {
      final existing = items.where((e) => e.sameLocation(s)).firstOrNull;
      while (reserved.contains(next)) {
        next++;
      }
      final source = existing ?? s.copyWith(number: next++);
      if (existing == null) items.add(source);
      if (!inserted.contains(source)) inserted.add(source);
    }
    return (copyWith(sources: items, nextNumber: next), inserted);
  }

  Memo withoutSource(int number) => copyWith(
    body: _removeReferences(body, {number}),
    sources: [
      for (final s in sources)
        if (s.number != number) s,
    ],
  );

  bool mentions(String paperId) => sources.any((s) => s.paperId == paperId);

  Json toJson() => {
    'id': id,
    'title': title,
    'body': body,
    'pinned': pinned,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'nextNumber': nextNumber,
    'sources': [for (final s in sources) s.toJson()],
  };
}
