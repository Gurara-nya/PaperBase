import 'package:flutter/foundation.dart';

import 'json.dart';
import 'name.dart';

enum PaperKind {
  article('期刊论文', 'article'),
  conference('会议论文', 'inproceedings'),
  preprint('预印本', 'misc'),
  thesis('学位论文', 'phdthesis'),
  book('图书', 'book'),
  report('技术报告', 'techreport'),
  manuscript('稿件', 'unpublished');

  const PaperKind(this.label, this.bibtex);

  final String label;
  final String bibtex;
}

enum ReadState {
  unread('未读'),
  reading('在读'),
  read('已读');

  const ReadState(this.label);

  final String label;
}

/// How far a paper has come on its way into the knowledge base.
enum IndexState {
  waiting('待索引'),
  parsing('解析中'),
  indexing('建索引'),
  extracting('抽取知识'),
  ready('已入知识库'),
  failed('解析失败'),
  noFile('缺少原文');

  const IndexState(this.label);

  final String label;

  bool get isBusy => this == parsing || this == indexing || this == extracting;
  bool get isProblem => this == failed || this == noFile;
}

/// A sentence in which a paper cites another paper of the library.
@immutable
class Mention {
  const Mention({
    required this.paperId,
    required this.quote,
    required this.page,
  });

  factory Mention.fromJson(Json json) => Mention(
    paperId: json.str('paperId'),
    quote: json.str('quote'),
    page: json.integer('page', 1),
  );

  final String paperId;
  final String quote;
  final int page;

  Json toJson() => {'paperId': paperId, 'quote': quote, 'page': page};
}

@immutable
class Paper {
  const Paper({
    required this.id,
    required this.title,
    this.authors = const [],
    this.year,
    this.venue = '',
    this.kind = PaperKind.article,
    this.doi = '',
    this.arxiv = '',
    this.volume = '',
    this.issue = '',
    this.pagesRange = '',
    this.abstract = '',
    this.summary = '',
    this.tags = const [],
    this.collections = const [],
    this.starred = false,
    this.reading = ReadState.unread,
    this.progress = 0,
    this.lastPage = 1,
    this.lastSpot = 0,
    this.pages = 0,
    this.bytes = 0,
    this.file = '',
    this.linked = false,
    this.digest = '',
    required this.addedAt,
    this.openedAt,
    this.state = IndexState.waiting,
    this.stateNote = '',
    this.note = '',
    this.mentions = const [],
    this.duplicateOf = '',
    this.demo = false,
  });

  factory Paper.fromJson(Json json) => Paper(
    id: json.str('id'),
    title: json.str('title'),
    authors: json.strings('authors'),
    year: json.numeric('year')?.toInt(),
    venue: json.str('venue'),
    kind: json.choice('kind', PaperKind.values, PaperKind.article),
    doi: json.str('doi'),
    arxiv: json.str('arxiv'),
    volume: json.str('volume'),
    issue: json.str('issue'),
    pagesRange: json.str('pagesRange'),
    abstract: json.str('abstract'),
    summary: json.str('summary'),
    tags: json.strings('tags'),
    collections: json.strings('collections'),
    starred: json.flag('starred'),
    reading: json.choice('reading', ReadState.values, ReadState.unread),
    progress: json.number('progress').clamp(0, 1).toDouble(),
    lastPage: json.integer('lastPage', 1),
    lastSpot: json.number('lastSpot').clamp(-1, 1).toDouble(),
    pages: json.integer('pages'),
    bytes: json.integer('bytes'),
    // Windows used to write its own kind of slash, which means nothing to
    // the other systems.
    file: json.flag('linked')
        ? json.str('file')
        : json.str('file').replaceAll(r'\', '/'),
    linked: json.flag('linked'),
    digest: json.str('digest'),
    addedAt: json.time('addedAt') ?? DateTime.now(),
    openedAt: json.time('openedAt'),
    state: json.choice('state', IndexState.values, IndexState.waiting),
    stateNote: json.str('stateNote'),
    note: json.str('note'),
    mentions: json.list('mentions', Mention.fromJson),
    duplicateOf: json.str('duplicateOf'),
    demo: json.flag('demo'),
    // Nothing is worked on while the app is closed.
  ).rested;

  final String id;
  final String title;
  final List<String> authors;
  final int? year;
  final String venue;
  final PaperKind kind;
  final String doi;
  final String arxiv;
  final String volume;
  final String issue;
  final String pagesRange;
  final String abstract;

  /// One line written by the backend.
  final String summary;
  final List<String> tags;
  final List<String> collections;
  final bool starred;
  final ReadState reading;

  /// 0 … 1, the furthest place reached.
  final double progress;
  final int lastPage;

  /// How far down [lastPage] the view began, as a share of its height. Less
  /// than nothing where the page before was still in view.
  final double lastSpot;
  final int pages;
  final int bytes;

  /// `asset:…` for a bundled sample, a path within the library folder with
  /// slashes as `/`, or an absolute path when [linked].
  final String file;

  /// The PDF stays where the user keeps it.
  final bool linked;
  final String digest;
  final DateTime addedAt;
  final DateTime? openedAt;
  final IndexState state;
  final String stateNote;
  final String note;
  final List<Mention> mentions;
  final String duplicateOf;

  /// Sample content, removable as a whole.
  final bool demo;

  bool get hasFile => file.isNotEmpty;

  bool get lacksMetadata =>
      authors.isEmpty || year == null || (venue.isEmpty && !demo);

  String get authorLine => switch (authors.length) {
    0 => '作者未知',
    1 || 2 || 3 => authors.join('、'),
    _ => '${authors.take(2).join('、')} 等 ${authors.length} 人',
  };

  /// "Lin 2024", for places too narrow for a title.
  String get shortName {
    final surname = authors.isEmpty
        ? (title.length > 12 ? title.substring(0, 12) : title)
        : splitName(authors.first).family;
    return year == null ? surname : '$surname $year';
  }

  String get sourceLine => [
    if (venue.isNotEmpty) venue,
    if (year case final year?) '$year',
  ].join(' · ');

  Paper copyWith({
    String? title,
    List<String>? authors,
    int? year,
    bool clearYear = false,
    String? venue,
    PaperKind? kind,
    String? doi,
    String? arxiv,
    String? volume,
    String? issue,
    String? pagesRange,
    String? abstract,
    String? summary,
    List<String>? tags,
    List<String>? collections,
    bool? starred,
    ReadState? reading,
    double? progress,
    int? lastPage,
    double? lastSpot,
    int? pages,
    int? bytes,
    String? file,
    bool? linked,
    String? digest,
    DateTime? addedAt,
    DateTime? openedAt,
    IndexState? state,
    String? stateNote,
    String? note,
    List<Mention>? mentions,
    String? duplicateOf,
  }) => Paper(
    id: id,
    title: title ?? this.title,
    authors: authors ?? this.authors,
    year: clearYear ? null : year ?? this.year,
    venue: venue ?? this.venue,
    kind: kind ?? this.kind,
    doi: doi ?? this.doi,
    arxiv: arxiv ?? this.arxiv,
    volume: volume ?? this.volume,
    issue: issue ?? this.issue,
    pagesRange: pagesRange ?? this.pagesRange,
    abstract: abstract ?? this.abstract,
    summary: summary ?? this.summary,
    tags: tags ?? this.tags,
    collections: collections ?? this.collections,
    starred: starred ?? this.starred,
    reading: reading ?? this.reading,
    progress: progress ?? this.progress,
    lastPage: lastPage ?? this.lastPage,
    lastSpot: lastSpot ?? this.lastSpot,
    pages: pages ?? this.pages,
    bytes: bytes ?? this.bytes,
    file: file ?? this.file,
    linked: linked ?? this.linked,
    digest: digest ?? this.digest,
    addedAt: addedAt ?? this.addedAt,
    openedAt: openedAt ?? this.openedAt,
    state: state ?? this.state,
    stateNote: stateNote ?? this.stateNote,
    note: note ?? this.note,
    mentions: mentions ?? this.mentions,
    duplicateOf: duplicateOf ?? this.duplicateOf,
    demo: demo,
  );

  /// Out of the hands of whoever worked on it.
  Paper get rested => state.isBusy ? copyWith(state: IndexState.waiting) : this;

  /// With what this record lacks filled in from [other], one of the same work.
  Paper completedBy(Paper other) => copyWith(
    // Without an author it was named after the largest type on a first page.
    title: authors.isEmpty && other.authors.isNotEmpty && other.title.isNotEmpty
        ? other.title
        : null,
    authors: authors.isEmpty ? other.authors : null,
    year: year ?? other.year,
    kind: venue.isEmpty && other.venue.isNotEmpty ? other.kind : null,
    venue: venue.isEmpty ? other.venue : null,
    doi: doi.isEmpty ? other.doi : null,
    arxiv: arxiv.isEmpty ? other.arxiv : null,
    volume: volume.isEmpty ? other.volume : null,
    issue: issue.isEmpty ? other.issue : null,
    pagesRange: pagesRange.isEmpty ? other.pagesRange : null,
    abstract: abstract.isEmpty ? other.abstract : null,
    tags: {...tags, ...other.tags}.toList(),
    collections: {...collections, ...other.collections}.toList(),
  );

  /// With what the backend made out about this work, as [read] has it. Facts
  /// that are there already stay; a field [read] leaves empty says nothing.
  Paper informedBy(Paper read) => completedBy(read).copyWith(
    summary: read.summary.isEmpty ? null : read.summary,
    mentions: read.mentions.isEmpty ? null : read.mentions,
  );

  /// The same file at another place leaves what was made of it as it is.
  Paper withFileOf(Paper other) => copyWith(
    file: other.file,
    linked: other.linked,
    digest: other.digest,
    pages: other.pages,
    bytes: other.bytes,
    lastPage: other.pages > 0 && lastPage > other.pages ? other.pages : null,
    lastSpot: other.pages > 0 && lastPage > other.pages ? 0 : null,
    state: digest == other.digest ? null : other.state,
    stateNote: digest == other.digest ? null : other.stateNote,
  );

  /// Whether it is said to repeat or cites one of [ids].
  bool pointsTo(Set<String> ids) =>
      ids.contains(duplicateOf) ||
      mentions.any((entry) => ids.contains(entry.paperId));

  /// With what pointed to [gone] pointing to [kept].
  Paper redirected(String gone, {required String to}) => copyWith(
    duplicateOf: duplicateOf == gone ? to : null,
    mentions: [
      for (final entry in mentions)
        entry.paperId == gone
            ? Mention(paperId: to, quote: entry.quote, page: entry.page)
            : entry,
    ],
  );

  Json toJson() => {
    'id': id,
    'title': title,
    'authors': authors,
    if (year != null) 'year': year,
    'venue': venue,
    'kind': kind.name,
    'doi': doi,
    'arxiv': arxiv,
    'volume': volume,
    'issue': issue,
    'pagesRange': pagesRange,
    'abstract': abstract,
    'summary': summary,
    'tags': tags,
    'collections': collections,
    'starred': starred,
    'reading': reading.name,
    'progress': progress,
    'lastPage': lastPage,
    'lastSpot': lastSpot,
    'pages': pages,
    'bytes': bytes,
    'file': file,
    'linked': linked,
    'digest': digest,
    'addedAt': addedAt.toIso8601String(),
    if (openedAt != null) 'openedAt': openedAt!.toIso8601String(),
    'state': state.name,
    'stateNote': stateNote,
    'note': note,
    'mentions': [for (final mention in mentions) mention.toJson()],
    'duplicateOf': duplicateOf,
    'demo': demo,
  };
}

@immutable
class Collection {
  const Collection({
    required this.id,
    required this.name,
    this.color = 1,
    this.note = '',
    this.demo = false,
  });

  factory Collection.fromJson(Json json) => Collection(
    id: json.str('id'),
    name: json.str('name'),
    color: json.integer('color', 1),
    note: json.str('note'),
    demo: json.flag('demo'),
  );

  final String id;
  final String name;

  /// Index into the app's seed colors.
  final int color;
  final String note;
  final bool demo;

  Collection copyWith({String? name, int? color, String? note}) => Collection(
    id: id,
    name: name ?? this.name,
    color: color ?? this.color,
    note: note ?? this.note,
    demo: demo,
  );

  Json toJson() => {
    'id': id,
    'name': name,
    'color': color,
    'note': note,
    'demo': demo,
  };
}

/// A passage the reader marked. It is found again by its text, so it survives
/// a file that was replaced by a cleaner copy.
@immutable
class Highlight {
  const Highlight({
    required this.id,
    required this.paperId,
    required this.page,
    required this.quote,
    this.at,
    this.color = 0,
    this.note = '',
    required this.createdAt,
    this.demo = false,
  });

  factory Highlight.fromJson(Json json) => Highlight(
    id: json.str('id'),
    paperId: json.str('paperId'),
    page: json.integer('page', 1),
    quote: json.str('quote'),
    at: json.numeric('at')?.toInt(),
    color: json.integer('color'),
    note: json.str('note'),
    createdAt: json.time('createdAt') ?? DateTime.now(),
    demo: json.flag('demo'),
  );

  final String id;
  final String paperId;
  final int page;
  final String quote;

  /// Where [quote] starts in the text of the page, which tells it from the
  /// same words elsewhere on it. Null where nobody knows.
  final int? at;
  final int color;
  final String note;
  final DateTime createdAt;
  final bool demo;

  /// A page-only bookmark uses the same durable mark record, with no fake
  /// quotation. Earlier servers already preserve IDs and allow empty quotes.
  bool get isBookmark => quote.isEmpty && id.startsWith('bookmark-');

  String get displayText => isBookmark ? '书签 · 第 $page 页' : quote;

  Highlight copyWith({
    int? page,
    String? quote,
    int? at,
    int? color,
    String? note,
  }) => Highlight(
    id: id,
    paperId: paperId,
    page: page ?? this.page,
    quote: quote ?? this.quote,
    at: at ?? this.at,
    color: color ?? this.color,
    note: note ?? this.note,
    createdAt: createdAt,
    demo: demo,
  );

  Json toJson() => {
    'id': id,
    'paperId': paperId,
    'page': page,
    'quote': quote,
    'at': ?at,
    'color': color,
    'note': note,
    'createdAt': createdAt.toIso8601String(),
    'demo': demo,
  };
}
