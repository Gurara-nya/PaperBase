import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../model/model.dart';
import '../state/library.dart' show Library;
import 'agent_workspace.dart';
import 'backend.dart';
import 'demo_backend.dart';
import 'importer.dart' show newId;
import 'knowledge_search.dart';
import 'metadata_lookup.dart';
import 'pdf_extractor.dart';
import 'pdf_source.dart';
import 'settings.dart';
import 'store.dart';

typedef PaperSyncCallback =
    void Function({
      List<Paper> learned,
      List<String> markedReady,
      List<Highlight> highlights,
      List<ReviewTask> reviews,
      List<PendingNote> notes,
    });

/// Pure local backend without embedded AI inference:
/// - Extracts per-page PDF text (`index/text/<id>.txt`) and detects in-library
///   citations locally via PDFium.
/// - Optionally resolves DOI & arXiv bibliographic records from Crossref/arXiv.
/// - Keeps `<library>/AGENTS.md` and `<library>/index/manifest.json` updated so
///   external agents always know where every PDF and text file lives.
/// - Watches `<library>/index/inbox/*.json` and `<library>/index/knowledge.json`
///   for results written back by external agents (or delivered via MCP).
class LocalBackend with KnowledgeAnswers implements PaperBackend {
  LocalBackend({
    required this.store,
    required this.sample,
    required this.readSettings,
    required this.readLibrary,
    KnowledgeBase initialKnowledge = const KnowledgeBase(),
    List<AgentCall> savedCalls = const [],
    Set<String> cachedDigests = const {},
    Set<String> preparedTexts = const {},
    this.onKnowledgeChanged,
    this.onExternalSync,
    this.embeddedHighlightReader,
    this.remoteAsk,
    this.remoteSaveKnowledge,
    MetadataLookup? lookup,
    this.pdfReader,
  }) : _own = initialKnowledge,
       _savedCalls = [...savedCalls],
       _cachedDigests = {...cachedDigests},
       _preparedTexts = {...preparedTexts},
       lookup = lookup ?? const MetadataLookup();

  static Future<LocalBackend> open(
    LibraryStore store,
    DemoBackend sample, {
    required AppSettings Function() readSettings,
    required Library Function() readLibrary,
    VoidCallback? onKnowledgeChanged,
    PaperSyncCallback? onExternalSync,
    Future<List<Highlight>> Function(Paper paper, List<String> pages)?
    embeddedHighlightReader,
    Future<PaperQaRecord?> Function(Paper paper, String question)? remoteAsk,
    Future<void> Function(Json raw)? remoteSaveKnowledge,
    MetadataLookup? lookup,
    PdfPagesReader? pdfReader,
  }) async {
    final knowledgeJson = await store.read('index/knowledge');
    final callsJson = await store.read('index/calls');
    final digestsDir = Directory(p.join(store.root.path, 'index', 'digests'));
    final digests = <String>{};
    if (await digestsDir.exists()) {
      await for (final entry in digestsDir.list()) {
        if (entry is File && entry.path.endsWith('.json')) {
          digests.add(p.basenameWithoutExtension(entry.path));
        }
      }
    }
    final textDir = Directory(p.join(store.root.path, 'index', 'text'));
    final prepared = <String>{};
    if (await textDir.exists()) {
      await for (final entry in textDir.list()) {
        if (entry is File && entry.path.endsWith('.txt')) {
          prepared.add(p.basenameWithoutExtension(entry.path));
        }
      }
    }
    return LocalBackend(
      store: store,
      sample: sample,
      readSettings: readSettings,
      readLibrary: readLibrary,
      initialKnowledge: knowledgeJson == null
          ? const KnowledgeBase()
          : KnowledgeBase.fromJson(knowledgeJson),
      savedCalls: callsJson == null
          ? const []
          : callsJson.list('calls', AgentCall.fromJson),
      cachedDigests: digests,
      preparedTexts: prepared,
      onKnowledgeChanged: onKnowledgeChanged,
      onExternalSync: onExternalSync,
      embeddedHighlightReader: embeddedHighlightReader,
      remoteAsk: remoteAsk,
      remoteSaveKnowledge: remoteSaveKnowledge,
      lookup: lookup,
      pdfReader: pdfReader,
    );
  }

  final LibraryStore store;
  final DemoBackend sample;
  final AppSettings Function() readSettings;
  final Library Function() readLibrary;
  final VoidCallback? onKnowledgeChanged;
  final PaperSyncCallback? onExternalSync;
  final Future<List<Highlight>> Function(Paper paper, List<String> pages)?
  embeddedHighlightReader;
  final Future<PaperQaRecord?> Function(Paper paper, String question)?
  remoteAsk;
  final Future<void> Function(Json raw)? remoteSaveKnowledge;
  final MetadataLookup lookup;
  final PdfPagesReader? pdfReader;

  KnowledgeBase _own;
  final List<AgentCall> _savedCalls;
  final Set<String> _cachedDigests;
  final Set<String> _preparedTexts;

  StreamSubscription<FileSystemEvent>? _indexWatcher;
  Timer? _syncDebounce;
  Timer? _manifestDebounce;
  bool _savingOwn = false;

  KnowledgeBase get ownKnowledge => _own;

  bool hasPreparedText(String paperId) => _preparedTexts.contains(paperId);

  /// Marks [paperId] as having a locally persisted `index/text/<id>.txt` file.
  void markTextPrepared(String paperId) => _preparedTexts.add(paperId);

  /// Clears prepared flag so `redo` re-extracts text and re-checks embedded
  /// annotations and external knowledge.
  void markForRedo(Iterable<String> ids) => _preparedTexts.removeAll(ids);

  @override
  KnowledgeBase get knowledge => _own.and(sample.knowledge);

  /// Only `review` is delegated to external agents rather than run inside the
  /// app; `service` and local PDF `indexing` prep are built in.
  @override
  Set<BackendPart> get missing => const {BackendPart.review};

  @override
  List<AgentCall> get recentCalls => [
    ..._savedCalls,
    if (readLibrary().hasDemo) ...sample.recentCalls,
  ];

  @override
  List<int> get dailyCalls {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = readLibrary().hasDemo
        ? [...sample.dailyCalls]
        : List.filled(14, 0);
    for (final call in _savedCalls) {
      final ago = today
          .difference(DateTime(call.time.year, call.time.month, call.time.day))
          .inDays;
      if (ago >= 0 && ago < 14) {
        days[13 - ago]++;
      }
    }
    return days;
  }

  void recordCall(AgentCall call) {
    if (call.demo) {
      return;
    }
    _savedCalls.insert(0, call);
    if (_savedCalls.length > 500) {
      _savedCalls.removeRange(500, _savedCalls.length);
    }
    store.write('index/calls', () => {
      'calls': [for (final entry in _savedCalls) entry.toJson()],
    });
  }

  Future<List<String>?> loadPages(Paper paper) async {
    final pages = await loadOrExtractPages(paper, store, reader: pdfReader);
    if (pages != null && pages.isNotEmpty) {
      _preparedTexts.add(paper.id);
    }
    return pages;
  }

  @override
  Future<Paper?> lookUp(Paper paper) =>
      lookup.lookUp(paper, enabled: readSettings().onlineLookup);

  bool _hasOwnKnowledgeFor(String paperId) =>
      _own.items.any((item) => item.passage.paperId == paperId);

  @override
  bool canIndex(Paper paper) {
    if (!paper.hasFile || paper.kind == PaperKind.manuscript) {
      return false;
    }
    if (paper.demo) {
      return sample.canIndex(paper);
    }
    // Never attempt background local PDFium extraction on a remote NAS paper
    // whose PDF has not been downloaded to this device's local cache yet.
    if (!paper.file.startsWith('asset:') && pdfReader == null) {
      final path = pdfPathOf(paper, store);
      if (path == null || !File(path).existsSync()) {
        return false;
      }
    }
    if (_hasOwnKnowledgeFor(paper.id)) {
      return true;
    }
    if (paper.digest.isNotEmpty && _cachedDigests.contains(paper.digest)) {
      return true;
    }
    // Needs local PDF page-text extraction, metadata lookup & annotation sync.
    return !_preparedTexts.contains(paper.id);
  }

  @override
  Stream<IndexProgress> index(Paper paper) async* {
    if (paper.demo) {
      yield* sample.index(paper);
      return;
    }
    if (paper.kind == PaperKind.manuscript) {
      throw const BackendMissing('待审稿件不入知识库');
    }

    // 1. Existing knowledge already in `index/knowledge.json` for this ID.
    if (_hasOwnKnowledgeFor(paper.id)) {
      await loadOrExtractPages(paper, store, reader: pdfReader);
      _preparedTexts.add(paper.id);
      yield const IndexProgress(IndexState.ready, 1);
      return;
    }

    // 2. Digest cache hit: same PDF content was already extracted before.
    if (paper.digest.isNotEmpty) {
      final cached = await _readDigestCache(paper.digest);
      if (cached != null) {
        final applied = _applyCachedDigest(paper, cached);
        await loadOrExtractPages(paper, store, reader: pdfReader);
        _preparedTexts.add(paper.id);
        await _saveOwnKnowledge();
        yield IndexProgress(
          IndexState.ready,
          1,
          read: [?applied],
        );
        return;
      }
    }

    // 3. Deterministic local PDF parsing: extract `index/text/<id>.txt`, check
    //    scan text layer, resolve Crossref/arXiv metadata, detect citations,
    //    and import embedded PDF / Lumina annotations.
    yield const IndexProgress(IndexState.parsing, 0.2, note: '提取逐页纯文本');
    final pages = await loadOrExtractPages(
      paper,
      store,
      reader: pdfReader,
      forceExtract: true,
    );
    if (pages == null || pages.isEmpty) {
      throw const BackendMissing('无法读取这份 PDF 原文');
    }
    final nonSpaceChars = pages
        .map((t) => t.replaceAll(RegExp(r'\s+'), '').length)
        .fold(0, (a, b) => a + b);
    if (nonSpaceChars < 60) {
      throw const BackendMissing('扫描件没有文字层，可交给外部 Agent 先做 OCR');
    }
    _preparedTexts.add(paper.id);

    var enriched = Paper(
      id: paper.id,
      title: '',
      pages: pages.length,
      addedAt: paper.addedAt,
    );
    final settings = readSettings();
    if (settings.onlineLookup &&
        (paper.doi.isNotEmpty || paper.arxiv.isNotEmpty) &&
        paper.lacksMetadata) {
      try {
        final found = await lookup.lookUp(paper, enabled: true);
        if (found != null) {
          enriched = enriched.completedBy(found);
        }
      } on Object {
        // Offline lookup failure never blocks local text preparation.
      }
    }

    final library = readLibrary();
    final mentions = detectMentionsInPages(paper, pages, library.works);
    if (mentions.isNotEmpty) {
      enriched = enriched.copyWith(mentions: mentions);
    }

    if (embeddedHighlightReader != null) {
      final imported = await embeddedHighlightReader!(paper, pages);
      if (imported.isNotEmpty) {
        onExternalSync?.call(highlights: imported);
      }
    }

    yield IndexProgress(
      IndexState.indexing,
      1,
      note: '已生成逐页文本，等待外部 Agent 抽取知识',
      read: [enriched],
    );

    scheduleManifestRefresh();

    // Return paper to `waiting` with prepared text on disk so external agents
    // see it in `manifest.json` / `AGENTS.md` and `QueueNotifier` does not loop.
    yield const IndexProgress(
      IndexState.waiting,
      1,
      note: '已生成逐页文本，可交给外部 Agent 抽取知识',
    );
  }

  /// Accepts knowledge extracted by an external agent (via MCP or `index/inbox`)
  /// and persists it to `index/knowledge.json` and `index/digests/`.
  Future<({int items, int claims})> ingestAgentPaper(Json raw) async {
    final paperId = raw.str('paper_id', raw.str('paperId')).trim();
    if (paperId.isEmpty) {
      throw const BackendMissing('缺少 paper_id');
    }
    final library = readLibrary();
    final target = library.papers[paperId];
    if (target != null && target.kind == PaperKind.manuscript) {
      throw const BackendMissing('待审稿件不能写入知识库');
    }
    final pages = target == null ? null : await loadPages(target);
    final submission = AgentWorkspace.parsePaperSubmission(
      raw: raw,
      target: target,
      pages: pages,
      existingOwn: _own,
    );
    _own = _own.mergedForPaper(paperId, submission.knowledge);
    await _saveOwnKnowledge();

    if (target != null && target.digest.isNotEmpty) {
      await _writeDigestCache(
        target.digest,
        knowledge: submission.knowledge,
        read: submission.read,
      );
    }
    onExternalSync?.call(
      learned: [?submission.read],
      markedReady: [if (target != null) paperId],
    );
    scheduleManifestRefresh();
    if (remoteSaveKnowledge != null) {
      unawaited(
        remoteSaveKnowledge!(raw).catchError((Object _) {
          // Local knowledge.json is already saved; NAS sync can retry later.
        }),
      );
    }
    return (
      items: submission.knowledge.items.length,
      claims: submission.knowledge.claims.length,
    );
  }

  /// Reloads `index/knowledge.json` and consumes any JSON files placed in
  /// `index/inbox/` by external agents.
  Future<int> reloadExternalChanges() async {
    var applied = 0;
    final inbox = AgentWorkspace.inboxDir(store);
    if (await inbox.exists()) {
      final files = [
        await for (final entry in inbox.list())
          if (entry is File && entry.path.toLowerCase().endsWith('.json')) entry,
      ]..sort((a, b) => a.path.compareTo(b.path));

      for (final file in files) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is Map) {
            applied += await _consumeInboxMap(decoded.cast<String, dynamic>());
          }
          final doneDir = AgentWorkspace.inboxDoneDir(store);
          await doneDir.create(recursive: true);
          final stamp = DateTime.now().millisecondsSinceEpoch;
          await file.rename(
            p.join(doneDir.path, '${p.basenameWithoutExtension(file.path)}-$stamp.json'),
          );
        } on Object {
          // Keep malformed/in-flight file untouched for next retry or inspection.
        }
      }
    }

    if (!_savingOwn) {
      final disk = await store.read('index/knowledge');
      if (disk != null) {
        _own = KnowledgeBase.fromJson(disk);
        onKnowledgeChanged?.call();
        final library = readLibrary();
        final readyNow = <String>[
          for (final paper in library.works)
            if (!paper.demo &&
                paper.state == IndexState.waiting &&
                _hasOwnKnowledgeFor(paper.id))
              paper.id,
        ];
        if (readyNow.isNotEmpty) {
          applied += readyNow.length;
          onExternalSync?.call(markedReady: readyNow);
        }
      }
    }
    if (applied > 0) {
      scheduleManifestRefresh();
    }
    return applied;
  }

  Future<int> _consumeInboxMap(Json map) async {
    var count = 0;
    final library = readLibrary();

    // Single-paper shorthand or `papers: [...]` batch.
    final paperPayloads = <Json>[
      ...map.list('papers', (entry) => entry),
      if (map.str('paper_id', map.str('paperId')).isNotEmpty &&
          (map.containsKey('items') ||
              map.containsKey('summary') ||
              map.containsKey('metadata')))
        map,
    ];
    for (final raw in paperPayloads) {
      await ingestAgentPaper(raw);
      count++;
    }

    // Reviews batch or single review payload.
    final reviewPayloads = <Json>[
      ...map.list('reviews', (entry) => entry),
      if (map.containsKey('findings')) map,
    ];
    if (reviewPayloads.isNotEmpty) {
      final referencedIds = <String>{};
      for (final raw in reviewPayloads) {
        final msId = raw.str('manuscript_id', raw.str('manuscriptId')).trim();
        if (msId.isNotEmpty) {
          referencedIds.add(msId);
        } else {
          for (final pItem in library.papers.values) {
            if (pItem.kind == PaperKind.manuscript) {
              referencedIds.add(pItem.id);
              break;
            }
          }
        }
        for (final f in raw.list('findings', (entry) => entry)) {
          for (final ev in f.list('evidence', (entry) => entry)) {
            final pid = ev.str('paperId', ev.str('paper_id')).trim();
            if (pid.isNotEmpty) {
              referencedIds.add(pid);
            }
          }
        }
      }
      final pagesByPaper = <String, List<String>>{};
      for (final pid in referencedIds) {
        final targetPaper = library.papers[pid];
        if (targetPaper != null && targetPaper.hasFile) {
          final pages = await loadPages(targetPaper);
          if (pages != null && pages.isNotEmpty) {
            pagesByPaper[pid] = pages;
          }
        }
      }
      final tasks = <ReviewTask>[
        for (final raw in reviewPayloads)
          ?AgentWorkspace.parseReviewSubmission(
            raw,
            library,
            pagesByPaper: pagesByPaper,
          ),
      ];
      if (tasks.isNotEmpty) {
        onExternalSync?.call(reviews: tasks);
        count += tasks.length;
      }
    }

    // Proposed notes batch (with verbatim quote verification).
    final notePayloads = map.list('notes', (entry) => entry);
    final notes = <PendingNote>[];
    for (final raw in notePayloads) {
      final pid = raw.str('paper_id', raw.str('paperId')).trim();
      final text = raw.str('text').trim();
      if (pid.isEmpty || text.isEmpty) {
        continue;
      }
      final targetPaper = library.papers[pid];
      final targetPages =
          targetPaper != null && targetPaper.hasFile
              ? await loadPages(targetPaper)
              : null;
      final verifiedPassages = AgentWorkspace.verifyNotePassages(
        raw.list('passages', NotePassage.fromJson),
        targetPages,
      );
      notes.add(
        PendingNote(
          id: newId('pn'),
          paperId: pid,
          agent: raw.str('agent', '外部 Agent'),
          text: text,
          passages: verifiedPassages,
          createdAt: DateTime.now(),
        ),
      );
    }
    if (notes.isNotEmpty) {
      onExternalSync?.call(notes: notes);
      count += notes.length;
    }
    return count;
  }

  /// Watches `<library>/index/` so files written by external agents appear live.
  Future<void> startWatchingIndex() async {
    await stopWatchingIndex();
    final indexDir = Directory(p.join(store.root.path, 'index'));
    await indexDir.create(recursive: true);
    await AgentWorkspace.inboxDir(store).create(recursive: true);
    await reloadExternalChanges();
    try {
      _indexWatcher = indexDir.watch(recursive: true).listen((event) {
        if (_savingOwn) {
          return;
        }
        final lower = event.path.toLowerCase();
        if (lower.contains('${p.separator}done${p.separator}') ||
            lower.endsWith('.tmp') ||
            lower.endsWith('.bak') ||
            lower.endsWith('manifest.json') ||
            lower.endsWith('calls.json') ||
            lower.endsWith('pending_notes.json')) {
          return;
        }
        if (lower.endsWith('.json')) {
          _syncDebounce?.cancel();
          _syncDebounce = Timer(
            const Duration(milliseconds: 450),
            () => unawaited(reloadExternalChanges()),
          );
        }
      }, onError: (_) {});
    } on FileSystemException {
      // Directory watching not supported on this filesystem; manual reload still works.
    }
  }

  Future<void> stopWatchingIndex() async {
    _syncDebounce?.cancel();
    _manifestDebounce?.cancel();
    await _indexWatcher?.cancel();
    _indexWatcher = null;
  }

  void scheduleManifestRefresh() {
    _manifestDebounce?.cancel();
    _manifestDebounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        await AgentWorkspace.writeManifestAndGuide(
          store: store,
          library: readLibrary(),
          settings: readSettings(),
          ownKnowledge: _own,
          pdfReader: pdfReader,
        );
      } on Object {
        // Container or directory already disposed during shutdown/test teardown.
      }
    });
  }

  /// Replaces the local extracted knowledge base with an authoritative bundle
  /// streamed from the NAS SQLite server.
  Future<void> replaceSyncedKnowledge(KnowledgeBase synced) async {
    _own = synced;
    await _saveOwnKnowledge();
    scheduleManifestRefresh();
  }

  /// Searches locally available extracted pages (`index/text/<id>.txt` or a
  /// locally present PDF) for passages relevant to [question], without forcing
  /// a full PDF download for remote-only NAS papers.
  Future<List<Passage>> findLocalTextPassages(
    Paper paper,
    String question, {
    int limit = 5,
  }) async {
    final txtFile = textCacheFile(store, paper.id);
    if (!await txtFile.exists() && !paper.file.startsWith('asset:')) {
      final localPdf = pdfPathOf(paper, store);
      if (localPdf == null || !File(localPdf).existsSync()) {
        return const [];
      }
    }
    final pages = await loadPages(paper);
    if (pages == null || pages.isEmpty) {
      return const [];
    }
    return _findFullTextPassages(paper.id, pages, question, limit: limit);
  }

  @override
  Stream<AnswerPart> ask(Paper paper, String question) async* {
    if (_own.items.any((item) => item.passage.paperId == paper.id) ||
        sample.knowledge.items.any(
          (item) => item.passage.paperId == paper.id,
        )) {
      yield* super.ask(paper, question);
      return;
    }
    final pages = await loadPages(paper);
    if (pages == null || pages.isEmpty) {
      if (remoteAsk != null &&
          readSettings().nasEnabled &&
          readSettings().hasNasEndpoint) {
        final rec = await remoteAsk!(paper, question);
        if (rec != null) {
          yield AnswerPart(rec.answer, passages: rec.passages, done: true);
          return;
        }
      }
      throw const BackendMissing('这篇论文还没有整理出知识，也没有可读取的文字层');
    }
    await Future<void>.delayed(const Duration(milliseconds: 240));
    final passages = _findFullTextPassages(paper.id, pages, question, limit: 4);
    if (passages.isEmpty) {
      yield const AnswerPart('这篇论文里没有找到能回答这个问题的原文段落。', done: true);
      return;
    }
    final full = [
      for (final (idx, passage) in passages.indexed)
        '${passage.quote} [${idx + 1}]',
    ].join('\n\n');
    yield AnswerPart(full, passages: passages, done: true);
  }

  @override
  bool canReview(Paper manuscript) => sample.canReview(manuscript);

  @override
  Stream<ReviewEvent> review(ReviewTask task) async* {
    final manuscript = readLibrary().papers[task.manuscriptId];
    if (manuscript != null && manuscript.demo) {
      yield* sample.review(task);
      return;
    }
    throw const BackendMissing('审阅由外部 Agent 处理：可在新建审阅页一键复制文件路径与审稿指令');
  }

  // Persistence helpers

  Future<void> _saveOwnKnowledge() async {
    _savingOwn = true;
    try {
      final dir = Directory(p.join(store.root.path, 'index'));
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, 'knowledge.json'));
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(encodeKnowledgeJson(_own), flush: true);
      if (await file.exists()) {
        final bak = File('${file.path}.bak');
        if (await bak.exists()) {
          await bak.delete();
        }
        await file.rename(bak.path);
      }
      await tmp.rename(file.path);
      onKnowledgeChanged?.call();
    } finally {
      _savingOwn = false;
    }
  }

  File _digestFile(String digest) =>
      File(p.join(store.root.path, 'index', 'digests', '$digest.json'));

  Future<Json?> _readDigestCache(String digest) async {
    final file = _digestFile(digest);
    if (!await file.exists()) {
      return null;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } on Exception {
      return null;
    }
  }

  Future<void> _writeDigestCache(
    String digest, {
    required KnowledgeBase knowledge,
    Paper? read,
  }) async {
    try {
      final file = _digestFile(digest);
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'knowledge': knowledge.toJson(),
          if (read != null) 'read': read.toJson(),
        }),
        flush: true,
      );
      await tmp.rename(file.path);
      _cachedDigests.add(digest);
    } on FileSystemException {
      // Optional cache.
    }
  }

  Paper? _applyCachedDigest(Paper paper, Json cached) {
    final kJson = cached.object('knowledge');
    if (kJson != null) {
      final rawBase = KnowledgeBase.fromJson(kJson);
      final remapped = KnowledgeBase(
        items: [
          for (final (idx, item) in rawBase.items.indexed)
            item.forPaper(paper.id, itemId: '${paper.id}#${idx + 1}'),
        ],
        concepts: rawBase.concepts,
        links: rawBase.links,
        claims: [
          for (final claim in rawBase.claims)
            Claim(
              id: claim.id,
              text: claim.text,
              topic: claim.topic,
              evidence: [for (final ev in claim.evidence) ev.from(paper.id)],
            ),
        ],
      );
      _own = _own.mergedForPaper(paper.id, remapped);
    }
    final rJson = cached.object('read');
    if (rJson == null) {
      return null;
    }
    final old = Paper.fromJson(rJson);
    return Paper(
      id: paper.id,
      title: old.title,
      authors: old.authors,
      year: old.year,
      venue: old.venue,
      kind: old.kind,
      doi: old.doi,
      arxiv: old.arxiv,
      volume: old.volume,
      issue: old.issue,
      pagesRange: old.pagesRange,
      abstract: old.abstract,
      summary: old.summary,
      mentions: old.mentions,
      addedAt: paper.addedAt,
    );
  }

  static List<Passage> _findFullTextPassages(
    String paperId,
    List<String> pages,
    String question, {
    required int limit,
  }) {
    final asked = termsOf(question);
    if (asked.isEmpty) {
      return const [];
    }
    final scored = <({Passage passage, double score})>[];
    for (final (idx, pageText) in pages.indexed) {
      final collapsed = pageText
          .replaceAll(RegExp(r'-\r?\n\s*'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      for (final sentence in collapsed.split(RegExp(r'(?<=[.!?。！？])\s+'))) {
        final clean = sentence.trim();
        if (clean.length < 24 || clean.length > 360) {
          continue;
        }
        final own = termsOf(clean);
        final overlap = asked.intersection(own).length;
        if (overlap == 0) {
          continue;
        }
        final score = overlap / math.max(1, asked.length);
        if (score >= 0.2) {
          scored.add((
            passage: Passage(paperId: paperId, quote: clean, page: idx + 1),
            score: score,
          ));
        }
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    return [for (final entry in scored.take(limit)) entry.passage];
  }
}
