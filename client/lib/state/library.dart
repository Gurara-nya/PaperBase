import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/backend.dart';
import '../data/demo_backend.dart';
import '../data/identifiers.dart';
import '../data/importer.dart';
import '../data/lumina_bridge.dart' show luminaHighlightPrefix;
import '../data/pdf_source.dart';
import '../data/settings.dart';
import '../model/model.dart';
import 'base.dart';
import 'notebook.dart';
import 'work.dart' show knowledgeRevisionProvider;

@immutable
class Library {
  const Library({
    this.papers = const {},
    this.collections = const [],
    this.highlights = const [],
    this.reviews = const [],
    this.keys = const [],
  });

  factory Library.fromJson(Json json) => Library(
    papers: _sound({
      for (final paper in json.list('papers', Paper.fromJson)) paper.id: paper,
    }),
    collections: json.list('collections', Collection.fromJson),
    highlights: json.list('highlights', Highlight.fromJson),
    reviews: json.list('reviews', ReviewTask.fromJson),
    keys: json.list('keys', AgentKey.fromJson),
  );

  /// [papers] with none of them said to repeat one that is not there.
  static Map<String, Paper> _sound(Map<String, Paper> papers) => {
    for (final paper in papers.values)
      paper.id:
          paper.duplicateOf.isEmpty || papers.containsKey(paper.duplicateOf)
          ? paper
          : paper.copyWith(duplicateOf: ''),
  };

  final Map<String, Paper> papers;
  final List<Collection> collections;
  final List<Highlight> highlights;
  final List<ReviewTask> reviews;
  final List<AgentKey> keys;

  /// Everything but manuscripts, which are reviewed rather than read up on.
  Iterable<Paper> get works =>
      papers.values.where((paper) => paper.kind != PaperKind.manuscript);

  bool get hasDemo => papers.values.any((paper) => paper.demo);

  /// The work [paper] seems to repeat.
  Paper? twinOf(Paper paper) =>
      Twins(works.where((own) => own.id != paper.id)).of(paper);

  Library copyWith({
    Map<String, Paper>? papers,
    List<Collection>? collections,
    List<Highlight>? highlights,
    List<ReviewTask>? reviews,
    List<AgentKey>? keys,
  }) => Library(
    papers: papers ?? this.papers,
    collections: collections ?? this.collections,
    highlights: highlights ?? this.highlights,
    reviews: reviews ?? this.reviews,
    keys: keys ?? this.keys,
  );

  /// Its lists hold the things themselves. An encoder has each of them turn
  /// into JSON when it gets there, so that thousands need not do so at once.
  Json toJson() => {
    'version': 1,
    'papers': [...papers.values],
    'collections': collections,
    'highlights': highlights,
    'reviews': reviews,
    'keys': keys,
  };
}

/// Tells which of the works put in is another file or record of the same work,
/// by its number or its title.
class Twins {
  Twins(Iterable<Paper> works) {
    works.forEach(put);
  }

  final _byDoi = <String, Paper>{};
  final _byArxiv = <String, Paper>{};
  final _byTitle = <String, Paper>{};

  static final _notLetters = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static String _doiOf(Paper paper) => paper.doi.toLowerCase();

  static String _arxivOf(Paper paper) => paper.arxiv.split('v').first;

  /// Nothing for a short title, such as "Introduction", which says too little.
  static String _titleOf(Paper paper) {
    final plain = paper.title.toLowerCase().replaceAll(_notLetters, '');
    return plain.length < 12 ? '' : plain;
  }

  /// Takes [paper] in, in place of what it was before.
  void put(Paper paper) {
    void note(Map<String, Paper> index, String key) {
      if (key.isNotEmpty && (index[key]?.id ?? paper.id) == paper.id) {
        index[key] = paper;
      }
    }

    note(_byDoi, _doiOf(paper));
    note(_byArxiv, _arxivOf(paper));
    note(_byTitle, _titleOf(paper));
  }

  Paper? of(Paper paper) =>
      _byDoi[_doiOf(paper)] ??
      _byArxiv[_arxivOf(paper)] ??
      _byTitle[_titleOf(paper)];

  /// Two versions of a work, such as a preprint and the article, each have a
  /// number of their own.
  static bool areVersions(Paper a, Paper b) =>
      a.doi.isNotEmpty && b.doi.isNotEmpty && _doiOf(a) != _doiOf(b);

  static final _word = RegExp(r'[\p{Script=Latin}\p{N}]+|\p{L}', unicode: true);

  static Set<String> _wordsOf(Paper paper) => {
    for (final match in _word.allMatches(paper.title.toLowerCase())) match[0]!,
  };

  /// Whether their titles have half of their words in common. A number read
  /// off a first page may be that of a work it cites.
  static bool areAlike(Paper a, Paper b) {
    final (one, other) = (_wordsOf(a), _wordsOf(b));
    final fewer = math.min(one.length, other.length);
    return fewer > 0 && one.intersection(other).length * 2 >= fewer;
  }
}

final savedLibraryProvider = Provider<Library>((ref) => const Library());

/// What came of an import, for the message after it.
@immutable
class ImportReport {
  const ImportReport({
    this.added = const [],
    this.completed = const [],
    this.known = const [],
    this.failed = const [],
  });

  final List<String> added;

  /// Records that were there and got a file or facts they lacked.
  final List<String> completed;
  final List<String> known;
  final List<({String name, String reason})> failed;

  String get message {
    final parts = [
      if (added.isNotEmpty) '导入 ${added.length} 篇',
      if (completed.isNotEmpty) '补全 ${completed.length} 篇',
      if (known.isNotEmpty) '${known.length} 篇已在库中',
      if (failed.isNotEmpty) '${failed.length} 篇失败',
    ];
    return parts.isEmpty ? '没有找到 PDF' : parts.join('，');
  }
}

class LibraryNotifier extends Notifier<Library> {
  @override
  Library build() => ref.read(savedLibraryProvider);

  void _set(Library next) {
    state = next;
    save();
  }

  void save() => ref.read(storeProvider).write('library', () => state.toJson());

  // Papers

  void editPaper(String id, Paper Function(Paper paper) edit) {
    final paper = state.papers[id];
    if (paper == null) {
      return;
    }
    _set(state.copyWith(papers: {...state.papers, id: edit(paper)}));
  }

  void editPapers(Iterable<String> ids, Paper Function(Paper paper) edit) {
    final papers = {...state.papers};
    for (final id in ids) {
      if (papers[id] case final paper?) {
        papers[id] = edit(paper);
      }
    }
    _set(state.copyWith(papers: papers));
  }

  void addPapers(Iterable<Paper> papers) {
    _set(
      state.copyWith(
        papers: {...state.papers, for (final paper in papers) paper.id: paper},
      ),
    );
  }

  /// Takes papers out and returns the library from before, to undo with.
  Library removePapers(Iterable<String> ids) {
    final before = state;
    final gone = ids.toSet();
    _set(
      state.copyWith(
        papers: _without(gone),
        highlights: [
          for (final entry in state.highlights)
            if (!gone.contains(entry.paperId)) entry,
        ],
        reviews: [
          for (final entry in state.reviews)
            if (!gone.contains(entry.manuscriptId)) entry,
        ],
      ),
    );
    return before;
  }

  Map<String, Paper> _without(Set<String> gone) => Library._sound({
    for (final paper in state.papers.values)
      if (!gone.contains(paper.id)) paper.id: paper,
  });

  /// Puts [ids] back as they were in [before], with their marks, their reviews
  /// and what pointed to them. Whatever else changed since then stays.
  void restore(Library before, Iterable<String> ids) {
    final wanted = ids.toSet();
    ref.read(notebookProvider.notifier).remapSources((s) {
      final index = s.previousIds.indexWhere(wanted.contains);
      if (index < 0) return s;
      return s.copyWith(
        paperId: s.previousIds[index],
        previousIds: s.previousIds.sublist(0, index),
      );
    });
    final reviews = {for (final entry in state.reviews) entry.id: entry};
    final marks = {
      for (final entry in state.highlights)
        if (!wanted.contains(entry.paperId)) entry.id: entry,
    };
    _set(
      state.copyWith(
        papers: Library._sound({
          for (final old in before.papers.values)
            if (wanted.contains(old.id))
              old.id: old.rested
            else if (state.papers[old.id] case final own?)
              old.id: old.pointsTo(wanted)
                  ? own.copyWith(
                      duplicateOf: wanted.contains(old.duplicateOf)
                          ? old.duplicateOf
                          : null,
                      mentions: old.mentions,
                    )
                  : own,
          for (final paper in state.papers.values)
            if (!before.papers.containsKey(paper.id)) paper.id: paper,
        }),
        highlights: [
          for (final old in before.highlights)
            if (wanted.contains(old.paperId)) old else ?marks.remove(old.id),
          ...marks.values,
        ],
        reviews: [
          for (final entry in state.reviews)
            if (!before.reviews.any((old) => old.id == entry.id)) entry,
          for (final old in before.reviews)
            if (reviews[old.id] case final own?)
              own.creditedAs(old)
            else if (wanted.contains(old.manuscriptId))
              old,
        ],
      ),
    );
  }

  /// Takes in what the backend made out about papers, each under its id. One
  /// that shows to be the same work as another by that is marked so.
  void learn(Iterable<Paper> read) {
    final papers = {...state.papers};
    for (final news in read) {
      final own = papers[news.id];
      if (own == null) {
        continue;
      }
      var whole = own.informedBy(news);
      papers[own.id] = whole;
      final isKnownAnew =
          (own.title, own.doi, own.arxiv) !=
          (whole.title, whole.doi, whole.arxiv);
      if (isKnownAnew &&
          whole.duplicateOf.isEmpty &&
          whole.kind != PaperKind.manuscript) {
        final twin = state.copyWith(papers: papers).twinOf(whole);
        if (twin != null && twin.duplicateOf != whole.id) {
          whole = whole.copyWith(duplicateOf: twin.id);
          papers[own.id] = whole;
        }
      }
    }
    _set(state.copyWith(papers: papers));
  }

  /// Folds [gone] into [kept], so that nothing either one has is lost: marks,
  /// notes, tags, and the file or the record where only one has it. What
  /// pointed to [gone] points to [kept] then.
  void mergePapers(String kept, String gone) {
    final a = state.papers[kept];
    final b = state.papers[gone];
    if (a == null || b == null || kept == gone) {
      return;
    }
    final facts = a.lacksMetadata && !b.lacksMetadata ? b : a;
    // Whoever works on that one will not find it any more, and what was drawn
    // from it goes by its id: its file is gone through again as this one's.
    final file = a.hasFile
        ? a
        : b.copyWith(
            state: b.state == IndexState.ready || b.state.isBusy
                ? IndexState.waiting
                : null,
          );
    final further = a.progress >= b.progress ? a : b;
    final opened = [?a.openedAt, ?b.openedAt]..sort();
    final merged = a.copyWith(
      title: facts.title,
      authors: facts.authors,
      year: facts.year ?? a.year ?? b.year,
      venue: facts.venue,
      kind: facts.kind,
      doi: a.doi.isEmpty ? b.doi : a.doi,
      arxiv: a.arxiv.isEmpty ? b.arxiv : a.arxiv,
      volume: facts.volume,
      issue: facts.issue,
      pagesRange: facts.pagesRange,
      abstract: a.abstract.isEmpty ? b.abstract : a.abstract,
      summary: a.summary.isEmpty ? b.summary : a.summary,
      tags: {...a.tags, ...b.tags}.toList(),
      collections: {...a.collections, ...b.collections}.toList(),
      starred: a.starred || b.starred,
      reading: a.reading.index >= b.reading.index ? a.reading : b.reading,
      progress: further.progress,
      lastPage: further.lastPage,
      lastSpot: further.lastSpot,
      file: file.file,
      linked: file.linked,
      digest: file.digest,
      pages: file.pages,
      bytes: file.bytes,
      state: file.state,
      stateNote: file.stateNote,
      addedAt: a.addedAt.isBefore(b.addedAt) ? a.addedAt : b.addedAt,
      openedAt: opened.lastOrNull,
      note: a.note.trim() == b.note.trim() || b.note.trim().isEmpty
          ? a.note
          : a.note.trim().isEmpty
          ? b.note
          : '${a.note.trimRight()}\n\n${b.note.trimLeft()}',
      mentions: [
        for (final entry in [...a.mentions, ...b.mentions])
          if (entry.paperId != kept && entry.paperId != gone) entry,
      ],
      // Either one may repeat a third.
      duplicateOf: [
        a.duplicateOf,
        b.duplicateOf,
      ].firstWhere((id) => id != kept && id != gone, orElse: () => ''),
    );
    ref
        .read(notebookProvider.notifier)
        .remapSources(
          (s) => s.paperId == gone
              ? s.copyWith(paperId: kept, previousIds: [...s.previousIds, gone])
              : s,
        );
    _set(
      state.copyWith(
        papers: {
          for (final paper in state.papers.values)
            if (paper.id == kept)
              kept: merged
            else if (paper.id != gone)
              paper.id: paper.pointsTo({gone})
                  ? paper.redirected(gone, to: kept)
                  : paper,
        },
        highlights: [
          for (final entry in state.highlights)
            entry.paperId == gone
                ? Highlight(
                    id: entry.id,
                    paperId: kept,
                    page: entry.page,
                    quote: entry.quote,
                    at: entry.at,
                    color: entry.color,
                    note: entry.note,
                    createdAt: entry.createdAt,
                  )
                : entry,
        ],
        reviews: [
          for (final task in state.reviews) task.credited(gone, to: kept),
        ],
      ),
    );
  }

  /// Puts [next] in the place of everything. Whoever worked on a paper in it
  /// has let go of it since.
  void replaceAll(Library next) => _set(
    next.copyWith(
      papers: {for (final paper in next.papers.values) paper.id: paper.rested},
    ),
  );

  /// Copies in the library folder that no record uses any more. Removing a
  /// paper leaves its file here, so an undo finds everything in place.
  Future<List<File>> orphans() async {
    final store = ref.read(storeProvider);
    final used = {
      for (final paper in state.papers.values)
        if (paper.hasFile && !paper.linked)
          p.normalize(p.join(store.root.path, paper.file)),
    };
    return [
      await for (final entry in store.papers.list())
        if (entry is File && !used.contains(p.normalize(entry.path))) entry,
    ];
  }

  Future<int> deleteOrphans() async {
    var deleted = 0;
    for (final file in await orphans()) {
      try {
        await file.delete();
        deleted++;
      } on FileSystemException {
        // Open elsewhere; it is still listed the next time.
      }
    }
    return deleted;
  }

  Future<ImportReport> importFiles(
    List<String> paths, {
    List<String> collections = const [],
    void Function(int done, int total)? onProgress,
  }) async {
    final added = <String>{};
    final completed = <String>{};
    final known = <String>{};
    final failed = <({String name, String reason})>[];

    // What was given, each file once, by a path that is the same for all ways
    // to write it.
    final given = <String, String>{};
    for (final path in paths) {
      final all = await FileSystemEntity.isDirectory(path)
          ? await filesUnder(path, const {'.pdf', '.bib'})
          : [path];
      for (final file in all) {
        given.putIfAbsent(p.canonicalize(file), () => file);
      }
    }
    Iterable<MapEntry<String, String>> endingIn(String extension) => given
        .entries
        .where((entry) => p.extension(entry.key).toLowerCase() == extension);

    // A record goes with the PDF it names and comes first, so that a PDF that
    // lies about as well finds it there.
    final records = <Paper>[];
    final files = <String, ({String path, Paper? record})>{};
    for (final MapEntry(value: file) in endingIn('.bib')) {
      try {
        for (final (:paper, :pdf) in await readBibtex(file)) {
          final path = p.normalize(p.join(p.dirname(file), pdf));
          if (pdf.isNotEmpty && await File(path).exists()) {
            files[p.canonicalize(path)] = (path: path, record: paper);
          } else {
            records.add(paper);
          }
        }
      } on FileSystemException {
        failed.add((name: p.basename(file), reason: '无法读取文件'));
      }
    }
    for (final MapEntry(:key, value: path) in endingIn('.pdf')) {
      files.putIfAbsent(key, () => (path: path, record: null));
    }

    final twins = Twins(state.works);
    void take(Iterable<Paper> papers, {String? into}) {
      final next = <String, Paper>{};
      for (final own in papers) {
        final paper = own.copyWith(
          collections: {...own.collections, ...collections}.toList(),
        );
        // As it is by now, which may not be as the index has it.
        final id = into ?? twins.of(paper)?.id;
        final twin = next[id] ?? state.papers[id];
        final Paper whole;
        if (twin == null ||
            into == null &&
                (twin.hasFile && paper.hasFile ||
                    Twins.areVersions(twin, paper) ||
                    !Twins.areAlike(twin, paper))) {
          whole = paper.copyWith(duplicateOf: twin?.id);
          added.add(whole.id);
        } else {
          final filled = twin.completedBy(paper);
          whole = paper.hasFile ? filled.withFileOf(paper) : filled;
          final isSame = const DeepCollectionEquality().equals(
            whole.copyWith(collections: twin.collections).toJson(),
            twin.toJson(),
          );
          if (isSame) {
            known.add(whole.id);
          } else if (!added.contains(whole.id)) {
            completed.add(whole.id);
          }
        }
        next[whole.id] = whole;
        twins.put(whole);
      }
      addPapers(next.values);
    }

    if (records.isNotEmpty) {
      take(records);
    }
    for (final (index, (:path, :record)) in files.values.indexed) {
      onProgress?.call(index, files.length);
      final outcome = await importPdf(
        path,
        store: ref.read(storeProvider),
        link: _links,
        holder: _holderOf,
      );
      switch (outcome) {
        case Imported(:final paper):
          take([
            record?.completedBy(paper).withFileOf(paper) ?? paper,
          ], into: _recordOf(paper.digest)?.id);
        case AlreadyThere(:final paperId):
          // It may still lack what the record says, or a collection.
          take([record ?? state.papers[paperId]!], into: paperId);
        case ImportFailed(:final path, :final reason):
          failed.add((name: p.basename(path), reason: reason));
          if (record != null) {
            take([record]);
          }
      }
    }
    return ImportReport(
      added: added.toList(),
      completed: completed.toList(),
      known: known.difference(completed).toList(),
      failed: failed,
    );
  }

  bool get _links => readsFolders && ref.read(settingsProvider).linkFiles;

  Paper? _recordOf(String digest) => state.papers.values.firstWhereOrNull(
    (paper) => paper.hasFile && paper.digest == digest,
  );

  /// Null also where the file has gone from its place, or the record could
  /// never get it back.
  Future<String?> _holderOf(String digest) async {
    final own = _recordOf(digest);
    final path = own == null ? null : pdfPathOf(own, ref.read(storeProvider));
    return path == null || await File(path).exists() ? own?.id : null;
  }

  /// Gives a record that lacks its original the PDF at [path]. Answers with
  /// what stood in the way, if anything did.
  Future<String?> attachFile(String id, String path) async {
    final outcome = await importPdf(
      path,
      store: ref.read(storeProvider),
      link: _links,
      holder: _holderOf,
    );
    final String owner;
    switch (outcome) {
      case ImportFailed(:final reason):
        return reason;
      case AlreadyThere(:final paperId):
        owner = paperId;
      case Imported(:final paper):
        owner = _recordOf(paper.digest)?.id ?? id;
        editPaper(owner, (own) => own.withFileOf(paper));
    }
    if (owner == id) {
      return null;
    }
    editPaper(id, (own) => own.copyWith(duplicateOf: owner));
    return '另一篇已经有这份 PDF，可以把两篇合并';
  }

  // Collections and tags

  Collection addCollection(String name, int color) {
    final collection = Collection(id: newId('c'), name: name, color: color);
    _set(state.copyWith(collections: [...state.collections, collection]));
    return collection;
  }

  void editCollection(String id, Collection Function(Collection) edit) => _set(
    state.copyWith(
      collections: [
        for (final entry in state.collections)
          if (entry.id == id) edit(entry) else entry,
      ],
    ),
  );

  /// Takes a collection away and returns the library from before, to undo with.
  Library removeCollection(String id) {
    final before = state;
    _set(
      state.copyWith(
        collections: [
          for (final entry in state.collections)
            if (entry.id != id) entry,
        ],
        papers: {
          for (final paper in state.papers.values)
            paper.id: paper.collections.contains(id)
                ? paper.copyWith(
                    collections: [
                      for (final entry in paper.collections)
                        if (entry != id) entry,
                    ],
                  )
                : paper,
        },
      ),
    );
    return before;
  }

  /// Puts a removed collection back in its place, with the papers that were in
  /// it.
  void restoreCollection(Library before, String id) {
    final now = {for (final entry in state.collections) entry.id: entry};
    if (now.containsKey(id)) {
      return;
    }
    _set(
      state.copyWith(
        collections: [
          for (final entry in before.collections)
            if (entry.id == id || now.containsKey(entry.id))
              now.remove(entry.id) ?? entry,
          ...now.values,
        ],
        papers: {
          for (final paper in state.papers.values)
            paper.id: before.papers[paper.id]?.collections.contains(id) ?? false
                ? paper.copyWith(collections: [...paper.collections, id])
                : paper,
        },
      ),
    );
  }

  void putInCollection(Iterable<String> ids, String collection, bool inside) =>
      editPapers(
        ids,
        (paper) => paper.copyWith(
          collections: [
            for (final entry in paper.collections)
              if (entry != collection) entry,
            if (inside) collection,
          ],
        ),
      );

  void setTag(Iterable<String> ids, String tag, bool on) => editPapers(
    ids,
    (paper) => paper.copyWith(
      tags: [
        for (final entry in paper.tags)
          if (entry != tag) entry,
        if (on) tag,
      ],
    ),
  );

  // Highlights

  Highlight bookmark(String paperId, int page) {
    for (final mark in state.highlights) {
      if (mark.isBookmark && mark.paperId == paperId && mark.page == page) {
        return mark;
      }
    }
    final mark = Highlight(
      id: newId('bookmark'),
      paperId: paperId,
      page: page,
      quote: '',
      color: 1,
      createdAt: DateTime.now(),
      demo: state.papers[paperId]?.demo ?? false,
    );
    _set(state.copyWith(highlights: [...state.highlights, mark]));
    return mark;
  }

  /// Marks a passage. One that is marked already takes the new color instead of
  /// a second mark on top.
  Highlight addHighlight({
    required String paperId,
    required int page,
    required String quote,
    required int color,
    int? at,
    String note = '',
  }) {
    final same = state.highlights
        .where(
          (entry) =>
              entry.paperId == paperId &&
              entry.page == page &&
              entry.quote == quote &&
              (entry.at == null || at == null || entry.at == at),
        )
        .firstOrNull;
    if (same != null) {
      final changed = same.copyWith(
        color: color,
        note: note.isEmpty ? null : note,
      );
      editHighlight(same.id, (_) => changed);
      return changed;
    }
    final highlight = Highlight(
      id: newId('h'),
      paperId: paperId,
      page: page,
      quote: quote,
      at: at,
      color: color,
      note: note,
      createdAt: DateTime.now(),
    );
    _set(state.copyWith(highlights: [...state.highlights, highlight]));
    return highlight;
  }

  void editHighlight(String id, Highlight Function(Highlight) edit) => _set(
    state.copyWith(
      highlights: [
        for (final entry in state.highlights)
          if (entry.id == id) edit(entry) else entry,
      ],
    ),
  );

  void removeHighlight(String id) => _set(
    state.copyWith(
      highlights: [
        for (final entry in state.highlights)
          if (entry.id != id) entry,
      ],
    ),
  );

  void restoreHighlight(Highlight highlight) {
    if (state.highlights.every((entry) => entry.id != highlight.id)) {
      _set(state.copyWith(highlights: [...state.highlights, highlight]));
    }
  }

  /// Synchronizes embedded annotations read from a PDF (such as `/LuminaData`
  /// saved by Lumina PDF) for [paperId], updating [newDigest] and [newBytes]
  /// when the PDF file was modified in place.
  int syncEmbeddedHighlights(
    String paperId,
    List<Highlight> incoming, {
    String? newDigest,
    int? newBytes,
    bool replaceExistingEmbedded = false,
  }) {
    final paper = state.papers[paperId];
    if (paper == null) {
      return 0;
    }
    final keptOthers = <Highlight>[];
    final ownNative = <String, Highlight>{};
    final previousEmbedded = <String, Highlight>{};
    for (final entry in state.highlights) {
      if (entry.paperId != paperId) {
        keptOthers.add(entry);
      } else if (entry.id.startsWith(luminaHighlightPrefix)) {
        previousEmbedded[entry.id] = entry;
      } else {
        ownNative[entry.id] = entry;
      }
    }
    final mergedEmbedded = <String, Highlight>{
      if (!replaceExistingEmbedded) ...previousEmbedded,
    };
    var changed = 0;
    for (final item in incoming) {
      // Round-trip update of a highlight originally created in PaperBase
      // (`pb-<id>` -> `<id>`).
      if (ownNative[item.id] case final existingNative?) {
        if (existingNative.quote != item.quote ||
            existingNative.note != item.note ||
            existingNative.color != item.color ||
            existingNative.page != item.page) {
          ownNative[item.id] = existingNative.copyWith(
            page: item.page,
            quote: item.quote,
            at: item.at ?? existingNative.at,
            color: item.color,
            note: item.note,
          );
          changed++;
        }
        continue;
      }
      final duplicateOfNative = ownNative.values.any(
        (entry) =>
            entry.page == item.page &&
            entry.quote.trim() == item.quote.trim() &&
            entry.note.trim() == item.note.trim(),
      );
      if (duplicateOfNative) {
        continue;
      }
      final prev = previousEmbedded[item.id];
      if (prev == null ||
          prev.quote != item.quote ||
          prev.note != item.note ||
          prev.color != item.color ||
          prev.page != item.page) {
        changed++;
      }
      mergedEmbedded[item.id] = item;
    }
    if (replaceExistingEmbedded) {
      for (final oldId in previousEmbedded.keys) {
        if (!mergedEmbedded.containsKey(oldId)) {
          changed++;
        }
      }
    }
    final updatedPapers =
        newDigest != null &&
            (paper.digest != newDigest || paper.bytes != newBytes)
        ? {
            ...state.papers,
            paperId: paper.copyWith(
              digest: newDigest,
              bytes: newBytes ?? paper.bytes,
            ),
          }
        : state.papers;
    if (changed == 0 && identical(updatedPapers, state.papers)) {
      return 0;
    }
    _set(
      state.copyWith(
        papers: updatedPapers,
        highlights: [
          ...keptOthers,
          ...ownNative.values,
          ...mergedEmbedded.values,
        ],
      ),
    );
    return changed;
  }

  // Reviews

  void putReview(ReviewTask task) {
    final known = state.reviews.any((entry) => entry.id == task.id);
    _set(
      state.copyWith(
        reviews: known
            ? [
                for (final entry in state.reviews)
                  if (entry.id == task.id) task else entry,
              ]
            : [task, ...state.reviews],
      ),
    );
  }

  void removeReview(String id) => _set(
    state.copyWith(
      reviews: [
        for (final entry in state.reviews)
          if (entry.id != id) entry,
      ],
    ),
  );

  void editFinding(
    String taskId,
    String findingId,
    Finding Function(Finding finding) edit,
  ) {
    final task = state.reviews.firstWhereOrNull((entry) => entry.id == taskId);
    if (task == null) {
      return;
    }
    putReview(
      task.copyWith(
        findings: [
          for (final finding in task.findings)
            if (finding.id == findingId) edit(finding) else finding,
        ],
      ),
    );
  }

  // Agent keys

  void putKey(AgentKey key) {
    final known = state.keys.any((entry) => entry.id == key.id);
    _set(
      state.copyWith(
        keys: known
            ? [
                for (final entry in state.keys)
                  if (entry.id == key.id) key else entry,
              ]
            : [...state.keys, key],
      ),
    );
  }

  void removeKey(String id) => _set(
    state.copyWith(
      keys: [
        for (final entry in state.keys)
          if (entry.id != id) entry,
      ],
    ),
  );

  // Sample content

  void addDemo(DemoLibrary demo) {
    _set(
      Library(
        papers: {
          for (final paper in demo.papers) paper.id: paper,
          ...state.papers,
        },
        collections: [
          ...state.collections,
          for (final entry in demo.collections)
            if (!state.collections.any((own) => own.id == entry.id)) entry,
        ],
        highlights: [
          ...state.highlights,
          for (final entry in demo.highlights)
            if (!state.highlights.any((own) => own.id == entry.id)) entry,
        ],
        reviews: [
          ...state.reviews,
          for (final entry in demo.reviews)
            if (!state.reviews.any((own) => own.id == entry.id)) entry,
        ],
        keys: [
          ...state.keys,
          for (final entry in demo.keys)
            if (!state.keys.any((own) => own.id == entry.id)) entry,
        ],
      ),
    );
  }

  void removeDemo() {
    final gone = {
      for (final paper in state.papers.values)
        if (paper.demo) paper.id,
    };
    // A sample collection the user filled is theirs by now.
    final used = {
      for (final paper in state.papers.values)
        if (!paper.demo) ...paper.collections,
    };
    _set(
      Library(
        papers: _without(gone),
        collections: [
          for (final entry in state.collections)
            if (!entry.demo || used.contains(entry.id)) entry,
        ],
        highlights: [
          for (final entry in state.highlights)
            if (!gone.contains(entry.paperId)) entry,
        ],
        reviews: [
          for (final entry in state.reviews)
            if (!entry.demo && !gone.contains(entry.manuscriptId)) entry,
        ],
        keys: [
          for (final entry in state.keys)
            if (!entry.demo) entry,
        ],
      ),
    );
  }
}

final libraryProvider = NotifierProvider<LibraryNotifier, Library>(
  LibraryNotifier.new,
);

final paperProvider = Provider.family<Paper?, String>(
  (ref, id) => ref.watch(libraryProvider.select((state) => state.papers[id])),
);

/// The knowledge drawn from papers that are in the library and processed.
final knowledgeProvider = Provider<KnowledgeBase>((ref) {
  ref.watch(knowledgeRevisionProvider);
  final ready = ref.watch(
    libraryProvider.select(
      (state) => _Ids({
        for (final paper in state.papers.values)
          if (paper.state == IndexState.ready) paper.id,
      }),
    ),
  );
  return ref.watch(backendProvider).knowledge.within(ready.ids);
});

/// The papers closest to one, best first.
final similarProvider = FutureProvider.autoDispose
    .family<List<Similar>, String>((ref, id) {
      final base = ref.watch(knowledgeProvider);
      final paper = ref.read(paperProvider(id));
      return paper == null
          ? const []
          : ref.watch(backendProvider).similarTo(paper, base);
    }, retry: (_, _) => null);

/// Equal by content, so a change of another field does not rebuild.
@immutable
class _Ids {
  const _Ids(this.ids);

  final Set<String> ids;

  @override
  bool operator ==(Object other) => other is _Ids && setEquals(ids, other.ids);

  @override
  int get hashCode => Object.hashAllUnordered(ids);
}

/// The marks in a paper in the order they are read in.
final highlightsProvider = Provider.family<List<Highlight>, String>((ref, id) {
  final all = ref.watch(libraryProvider.select((state) => state.highlights));
  return [
    for (final entry in all)
      if (entry.paperId == id) entry,
  ]..sort((a, b) {
    final page = a.page.compareTo(b.page);
    if (page != 0) {
      return page;
    }
    final at = (a.at ?? _unplaced).compareTo(b.at ?? _unplaced);
    return at != 0 ? at : a.createdAt.compareTo(b.createdAt);
  });
});

/// Stands for the place on the page of a mark that is known by its words only.
const _unplaced = 1 << 30;

// Browsing

enum PdfFilter {
  any('不限'),
  available('有 PDF'),
  missing('待补 PDF');

  const PdfFilter(this.label);
  final String label;

  bool holds(Paper paper) => switch (this) {
    any => true,
    available => paper.hasFile,
    missing => !paper.hasFile,
  };
}

enum SmartView {
  all('全部'),
  starred('星标'),
  unread('未读'),
  reading('在读'),
  care('待处理');

  const SmartView(this.label);

  final String label;

  bool holds(Paper paper) => switch (this) {
    all => true,
    starred => paper.starred,
    unread => paper.reading == ReadState.unread,
    reading => paper.reading == ReadState.reading,
    care =>
      paper.state.isProblem ||
          paper.duplicateOf.isNotEmpty ||
          (paper.lacksMetadata && !paper.demo),
  };
}

@immutable
class LibraryFilter {
  const LibraryFilter({
    this.query = '',
    this.view = SmartView.all,
    this.collection,
    this.tags = const {},
    this.kinds = const {},
    this.fromYear,
    this.toYear,
    this.withHighlights = false,
    this.withNotes = false,
    this.pdf = PdfFilter.any,
  });

  final String query;
  final SmartView view;
  final String? collection;
  final Set<String> tags;
  final Set<PaperKind> kinds;
  final int? fromYear;
  final int? toYear;
  final bool withHighlights;
  final bool withNotes;
  final PdfFilter pdf;

  /// How many conditions are set in the filter sheet.
  int get extra =>
      tags.length +
      kinds.length +
      (fromYear != null || toYear != null ? 1 : 0) +
      (withHighlights ? 1 : 0) +
      (withNotes ? 1 : 0) +
      (pdf != PdfFilter.any ? 1 : 0);

  bool get narrowed => extra > 0 || view != SmartView.all || collection != null;

  LibraryFilter get withoutExtras =>
      LibraryFilter(query: query, view: view, collection: collection);

  LibraryFilter copyWith({
    String? query,
    SmartView? view,
    String? Function()? collection,
    Set<String>? tags,
    Set<PaperKind>? kinds,
    int? Function()? fromYear,
    int? Function()? toYear,
    bool? withHighlights,
    bool? withNotes,
    PdfFilter? pdf,
  }) => LibraryFilter(
    query: query ?? this.query,
    view: view ?? this.view,
    collection: collection == null ? this.collection : collection(),
    tags: tags ?? this.tags,
    kinds: kinds ?? this.kinds,
    fromYear: fromYear == null ? this.fromYear : fromYear(),
    toYear: toYear == null ? this.toYear : toYear(),
    withHighlights: withHighlights ?? this.withHighlights,
    withNotes: withNotes ?? this.withNotes,
    pdf: pdf ?? this.pdf,
  );
}

class FilterNotifier extends Notifier<LibraryFilter> {
  @override
  LibraryFilter build() => const LibraryFilter();

  void change(LibraryFilter Function(LibraryFilter filter) edit) =>
      state = edit(state);
}

final filterProvider = NotifierProvider<FilterNotifier, LibraryFilter>(
  FilterNotifier.new,
);

/// What a search goes through in each paper. Kept for as long as something is
/// searched for: every letter typed goes through all of them again.
final _searchTextProvider = Provider.autoDispose((ref) => Expando<String>());

/// The same for what was marked in them, by paper.
final _markTextProvider = Provider.autoDispose((ref) {
  final marks = ref.watch(libraryProvider.select((state) => state.highlights));
  final texts = <String, StringBuffer>{};
  for (final mark in marks) {
    (texts[mark.paperId] ??= StringBuffer())
      ..writeln(mark.displayText.toLowerCase())
      ..writeln(mark.note.toLowerCase());
  }
  return texts.map((id, text) => MapEntry(id, '$text'));
});

/// Candidates for the view and collection counts. Search and filter once,
/// so the numbers on the strip agree with the narrowed library.
final matchingPapersProvider = Provider<List<Paper>>((ref) {
  final library = ref.watch(libraryProvider);
  final filter = ref.watch(filterProvider);
  final marked = {
    if (filter.withHighlights)
      for (final entry in library.highlights) entry.paperId,
  };
  final query = filter.query.trim();
  final bracketed = RegExp(r'^\[([^\[\]\s]+)\]$')
      .firstMatch(query)?[1]
      ?.toLowerCase();
  final identifier = PaperIdentifier.parse(query);
  final term = identifier?.searchTerm.toLowerCase() ?? query;
  final words = term
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();
  final searchText =
      words.isNotEmpty && identifier == null && bracketed == null;
  final texts = searchText ? ref.watch(_searchTextProvider) : null;
  final marks = searchText ? ref.watch(_markTextProvider) : null;
  bool matches(Paper paper) {
    if (bracketed != null) return paper.id.toLowerCase() == bracketed;
    if (identifier != null) {
      final raw = identifier.isDoi ? paper.doi : paper.arxiv;
      return PaperIdentifier.parse(raw)?.searchTerm.toLowerCase() == term;
    }
    if (texts == null || marks == null) {
      return true;
    }
    final text = texts[paper] ??= [
      paper.id,
      paper.title,
      ...paper.authors,
      paper.venue,
      '${paper.year ?? ''}',
      ...paper.tags,
      paper.abstract,
      paper.summary,
      paper.note,
      paper.doi,
      paper.arxiv,
    ].join('\n').toLowerCase();
    final marked = marks[paper.id] ?? '';
    return words.every((word) => text.contains(word) || marked.contains(word));
  }

  return [
    for (final paper in library.works)
      if (filter.pdf.holds(paper) &&
          (!filter.withNotes || paper.note.trim().isNotEmpty) &&
          filter.tags.every(paper.tags.contains) &&
          (filter.kinds.isEmpty || filter.kinds.contains(paper.kind)) &&
          (filter.fromYear == null || (paper.year ?? 0) >= filter.fromYear!) &&
          (filter.toYear == null || (paper.year ?? 9999) <= filter.toYear!) &&
          (!filter.withHighlights || marked.contains(paper.id)) &&
          matches(paper))
        paper,
  ];
});

/// The papers in view, in order.
final visiblePapersProvider = Provider<List<Paper>>((ref) {
  final filter = ref.watch(filterProvider);
  final (sort, ascending) = ref.watch(
    settingsProvider.select((state) => (state.sort, state.sortAscending)),
  );
  final papers = [
    for (final paper in ref.watch(matchingPapersProvider))
      if (filter.view.holds(paper) &&
          (filter.collection == null ||
              paper.collections.contains(filter.collection)))
        paper,
  ];
  final long = DateTime(1900);
  int compare(Paper a, Paper b) => switch (sort) {
    LibrarySort.added => a.addedAt.compareTo(b.addedAt),
    LibrarySort.opened => (a.openedAt ?? long).compareTo(b.openedAt ?? long),
    LibrarySort.year => (a.year ?? 0).compareTo(b.year ?? 0),
    LibrarySort.title => b.title.toLowerCase().compareTo(a.title.toLowerCase()),
    LibrarySort.author => (b.authors.firstOrNull ?? '~').compareTo(
      a.authors.firstOrNull ?? '~',
    ),
  };
  papers.sort((a, b) {
    final order = ascending ? compare(a, b) : compare(b, a);
    return order != 0 ? order : a.id.compareTo(b.id);
  });
  return papers;
});

/// The papers ticked for a batch action.
class SelectionNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void toggle(String id) =>
      state = state.contains(id) ? ({...state}..remove(id)) : {...state, id};

  void replace(Set<String> ids) => state = ids;

  void clear() => state = const {};
}

final selectionProvider = NotifierProvider<SelectionNotifier, Set<String>>(
  SelectionNotifier.new,
);

/// The paper shown in the detail pane.
class FocusedPaper extends Notifier<String?> {
  @override
  String? build() => null;

  void show(String? id) => state = id;
}

final focusedPaperProvider = NotifierProvider<FocusedPaper, String?>(
  FocusedPaper.new,
);
