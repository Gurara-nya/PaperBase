import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../model/model.dart';
import '../state/library.dart' show Library;
import 'backend.dart';
import 'demo_backend.dart';
import 'importer.dart' show newId;
import 'knowledge_search.dart';
import 'llm_client.dart';
import 'metadata_lookup.dart';
import 'pdf_extractor.dart';
import 'settings.dart';
import 'store.dart';

/// Real local implementation of [PaperBackend]:
/// - Reads and writes `index/knowledge.json` (one record per line) and caches
///   extracted paper knowledge by PDF SHA-256 under `index/digests/`.
/// - Resolves DOI & arXiv metadata from Crossref and arXiv.
/// - Parses PDFs page-by-page to `index/text/<id>.txt`, verifies every quote
///   against the PDF page text, and connects to any OpenAI-compatible model
///   (cloud API or local Ollama) for knowledge extraction, grounded Q&A, and
///   manuscript review (with strict manuscript privacy controls).
class LocalBackend with KnowledgeAnswers implements PaperBackend {
  LocalBackend({
    required this.store,
    required this.sample,
    required this.readSettings,
    required this.readLibrary,
    KnowledgeBase initialKnowledge = const KnowledgeBase(),
    List<AgentCall> savedCalls = const [],
    Set<String> cachedDigests = const {},
    this.onKnowledgeChanged,
    MetadataLookup? lookup,
    LlmClient? llm,
    this.pdfReader,
  }) : _own = initialKnowledge,
       _savedCalls = [...savedCalls],
       _cachedDigests = {...cachedDigests},
       lookup = lookup ?? const MetadataLookup(),
       llm = llm ?? const LlmClient();

  static Future<LocalBackend> open(
    LibraryStore store,
    DemoBackend sample, {
    required AppSettings Function() readSettings,
    required Library Function() readLibrary,
    VoidCallback? onKnowledgeChanged,
    MetadataLookup? lookup,
    LlmClient? llm,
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
      onKnowledgeChanged: onKnowledgeChanged,
      lookup: lookup,
      llm: llm,
      pdfReader: pdfReader,
    );
  }

  final LibraryStore store;
  final DemoBackend sample;
  final AppSettings Function() readSettings;
  final Library Function() readLibrary;
  final VoidCallback? onKnowledgeChanged;
  final MetadataLookup lookup;
  final LlmClient llm;
  final PdfPagesReader? pdfReader;

  KnowledgeBase _own;
  final List<AgentCall> _savedCalls;
  final Set<String> _cachedDigests;

  KnowledgeBase get ownKnowledge => _own;

  @override
  KnowledgeBase get knowledge => _own.and(sample.knowledge);

  @override
  Set<BackendPart> get missing => const {};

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

  Future<List<String>?> loadPages(Paper paper) =>
      loadOrExtractPages(paper, store, reader: pdfReader);

  @override
  Future<Paper?> lookUp(Paper paper) =>
      lookup.lookUp(paper, enabled: readSettings().onlineLookup);

  @override
  bool canIndex(Paper paper) {
    if (!paper.hasFile || paper.kind == PaperKind.manuscript) {
      return false;
    }
    if (paper.demo) {
      return sample.canIndex(paper);
    }
    if (paper.digest.isNotEmpty && _cachedDigests.contains(paper.digest)) {
      return true;
    }
    return readSettings().hasModel;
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

    // Digest cache hit: reuse previously extracted knowledge immediately.
    if (paper.digest.isNotEmpty) {
      final cached = await _readDigestCache(paper.digest);
      if (cached != null) {
        final applied = _applyCachedDigest(paper, cached);
        await _saveOwnKnowledge();
        yield IndexProgress(
          IndexState.ready,
          1,
          read: [?applied],
        );
        return;
      }
    }

    final settings = readSettings();
    if (!settings.hasModel) {
      throw const BackendMissing('请先在“工具 → 模型与解析”里填好大模型接口和名称');
    }

    // Stage 1: Parse PDF pages, check OCR requirement, enrich metadata & mentions.
    yield const IndexProgress(IndexState.parsing, 0.15, note: '逐页提取文字层');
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
      throw const BackendMissing('扫描件没有文字层，需要先做 OCR');
    }

    Paper enriched = Paper(
      id: paper.id,
      title: '',
      pages: pages.length,
      addedAt: paper.addedAt,
    );
    if (settings.onlineLookup &&
        (paper.doi.isNotEmpty || paper.arxiv.isNotEmpty) &&
        paper.lacksMetadata) {
      try {
        final found = await lookup.lookUp(paper, enabled: true);
        if (found != null) {
          enriched = enriched.completedBy(found);
        }
      } on Object {
        // Offline or unregistered identifier should never abort PDF indexing.
      }
    }
    final library = readLibrary();
    final mentions = detectMentionsInPages(paper, pages, library.works);
    if (mentions.isNotEmpty) {
      enriched = enriched.copyWith(mentions: mentions);
    }
    yield IndexProgress(
      IndexState.parsing,
      1,
      note: '已解析 ${pages.length} 页',
      read: [enriched],
    );

    // Stage 2: Segment pages & prepare concept/claim context.
    yield const IndexProgress(IndexState.indexing, 0.4, note: '整理章节与概念上下文');
    final windows = _buildExtractionWindows(pages);
    yield const IndexProgress(IndexState.indexing, 1, note: '分段就绪');

    // Stage 3: Extract structured knowledge with LLM + strict quote check.
    yield const IndexProgress(IndexState.extracting, 0.1, note: '调用模型抽取知识条目');
    final extractedItems = <KnowledgeItem>[];
    final extractedConcepts = <String, Concept>{
      for (final c in _own.concepts) c.id: c,
    };
    final extractedLinks = <ConceptLink>[];
    final extractedClaims = <Claim>[];
    var summary = '';
    Paper? llmMeta;

    for (final (wIndex, window) in windows.indexed) {
      final currentSettings = readSettings();
      if (!currentSettings.hasModel) {
        throw const BackendMissing('大模型配置已被清空，暂停抽取');
      }
      final json = await llm.completeJson(
        settings: currentSettings,
        system: _extractionSystemPrompt,
        user: _buildExtractionUserPrompt(
          paper: paper.completedBy(enriched),
          windowText: window,
          isFirstWindow: wIndex == 0,
          existingConcepts: extractedConcepts.values.take(60).toList(),
          existingClaims: _own.claims.take(35).toList(),
        ),
      );
      if (wIndex == 0) {
        summary = json.str('summary').trim();
        llmMeta = _metadataFromLlm(paper, json.object('metadata'));
      }
      for (final cJson in json.list('concepts', (c) => c)) {
        final id = _normalizeConceptId(
          cJson.str('id'),
          cJson.str('english', cJson.str('name')),
        );
        final name = cJson.str('name').trim();
        if (id.isNotEmpty && name.isNotEmpty) {
          extractedConcepts[id] = Concept(
            id: id,
            name: name,
            english: cJson.str('english').trim(),
            definition: cJson.str('definition').trim(),
            aliases: cJson.strings('aliases'),
          );
        }
      }
      for (final lJson in json.list('links', (l) => l)) {
        final from = lJson.str('from').trim();
        final to = lJson.str('to').trim();
        final label = lJson.str('label').trim();
        if (from.isNotEmpty && to.isNotEmpty && label.isNotEmpty) {
          extractedLinks.add(ConceptLink(from: from, to: to, label: label));
        }
      }
      for (final iJson in json.list('items', (i) => i)) {
        final text = iJson.str('text').trim();
        final rawQuote = iJson.str('quote').trim();
        final rawPage = iJson.integer('page', 1);
        final verified = verifyQuoteOnPages(pages, rawQuote, rawPage);
        if (text.isEmpty || verified == null) {
          continue;
        }
        final validConcepts = [
          for (final cid in iJson.strings('concepts'))
            if (extractedConcepts.containsKey(cid)) cid,
        ];
        extractedItems.add(
          KnowledgeItem(
            id: '${paper.id}#${extractedItems.length + 1}',
            kind: iJson.choice(
              'kind',
              KnowledgeKind.values,
              KnowledgeKind.result,
            ),
            text: text,
            passage: Passage(
              paperId: paper.id,
              quote: verified.quote,
              page: verified.page,
              section: iJson.str('section').trim(),
            ),
            concepts: validConcepts,
          ),
        );
      }
      for (final clJson in json.list('claims', (c) => c)) {
        final claimText = clJson.str('text').trim();
        final verifiedEv = <Evidence>[];
        for (final evJson in clJson.list('evidence', (e) => e)) {
          final verified = verifyQuoteOnPages(
            pages,
            evJson.str('quote'),
            evJson.integer('page', 1),
          );
          if (verified != null) {
            verifiedEv.add(
              Evidence(
                stance: evJson.choice(
                  'stance',
                  Stance.values,
                  Stance.supports,
                ),
                note: evJson.str('note').trim(),
                passage: Passage(
                  paperId: paper.id,
                  quote: verified.quote,
                  page: verified.page,
                  section: evJson.str('section').trim(),
                ),
              ),
            );
          }
        }
        if (claimText.isNotEmpty && verifiedEv.isNotEmpty) {
          final existing = _own.claims.firstWhereOrNull(
            (c) => c.id == clJson.str('id') || c.text.trim() == claimText,
          );
          extractedClaims.add(
            Claim(
              id: existing?.id ?? newId('cl'),
              text: existing?.text ?? claimText,
              topic: clJson.str('topic', existing?.topic ?? '').trim(),
              evidence: verifiedEv,
            ),
          );
        }
      }
      yield IndexProgress(
        IndexState.extracting,
        (wIndex + 1) / windows.length,
        note: '已核对 ${extractedItems.length} 条原句证据',
      );
    }

    final usedConcepts = <String>{
      for (final item in extractedItems) ...item.concepts,
    };
    final paperKnowledge = KnowledgeBase(
      items: extractedItems,
      concepts: [
        for (final entry in extractedConcepts.entries)
          if (usedConcepts.contains(entry.key)) entry.value,
      ],
      links: [
        for (final link in extractedLinks)
          if (usedConcepts.contains(link.from) &&
              usedConcepts.contains(link.to))
            link,
      ],
      claims: extractedClaims,
    );

    _own = _own.mergedForPaper(paper.id, paperKnowledge);
    await _saveOwnKnowledge();

    var finalRead = enriched;
    if (llmMeta != null) {
      finalRead = finalRead.completedBy(llmMeta);
    }
    if (summary.isNotEmpty) {
      finalRead = finalRead.copyWith(summary: summary);
    }

    if (paper.digest.isNotEmpty) {
      await _writeDigestCache(
        paper.digest,
        knowledge: paperKnowledge,
        read: finalRead,
      );
    }

    yield IndexProgress(IndexState.ready, 1, read: [finalRead]);
  }

  @override
  Stream<AnswerPart> ask(Paper paper, String question) async* {
    final settings = readSettings();
    final canUseLlm =
        settings.hasModel &&
        (paper.kind != PaperKind.manuscript ||
            settings.canSendManuscriptToModel);

    // Gather structured items for this paper plus matching full-text passages.
    final itemHits = await KnowledgeSearch.of(
      knowledge,
    ).answersOf(paper.id, question, limit: 4);
    final passages = <Passage>[for (final item in itemHits) item.passage];
    final snippets = <String>[
      for (final item in itemHits)
        '${item.text}\n原句（第 ${item.passage.page} 页）：${item.passage.quote}',
    ];

    final pages = await loadPages(paper);
    if (pages != null && pages.isNotEmpty && passages.length < 5) {
      final pageMatches = _findFullTextPassages(
        paper.id,
        pages,
        question,
        alreadyQuoted: {for (final p in passages) p.quote},
        limit: 5 - passages.length,
      );
      for (final p in pageMatches) {
        passages.add(p);
        snippets.add('原文段落（第 ${p.page} 页）：${p.quote}');
      }
    }

    if (!canUseLlm) {
      if (itemHits.isNotEmpty) {
        yield* super.ask(paper, question);
        return;
      }
      if (passages.isEmpty) {
        if (paper.hasFile) {
          yield const AnswerPart('这篇论文里没有找到能回答这个问题的段落。', done: true);
          return;
        }
        throw const BackendMissing('这篇论文还没有整理出知识，也没有可读取的 PDF');
      }
      final full = [
        for (final (idx, p) in passages.indexed) '${p.quote} [${idx + 1}]',
      ].join('\n\n');
      yield AnswerPart(full, passages: passages, done: true);
      return;
    }

    if (passages.isEmpty) {
      yield const AnswerPart('这篇论文里没有找到能回答这个问题的依据。', done: true);
      return;
    }

    final contextBlock = [
      for (final (idx, snippet) in snippets.indexed) '[${idx + 1}] $snippet',
    ].join('\n\n');

    var latest = '';
    await for (final growing in llm.streamText(
      settings: settings,
      system:
          '你是严谨的学术阅读助手。只根据给出的本篇论文证据段落用中文回答问题，'
          '在每句结论后用 [1] [2] 标注所依据的段落编号。论文证据里没有说到的内容直接说明没有，绝不编造。',
      user: '论文：${paper.title}\n问题：$question\n\n本篇证据段落：\n$contextBlock',
    )) {
      latest = growing;
      yield AnswerPart(growing, passages: passages);
    }
    yield AnswerPart(
      latest.isEmpty ? '模型没有返回回答。' : latest,
      passages: passages,
      done: true,
    );
  }

  @override
  bool canReview(Paper manuscript) {
    if (manuscript.demo) {
      return sample.canReview(manuscript);
    }
    if (!manuscript.hasFile) {
      return false;
    }
    return readSettings().canSendManuscriptToModel;
  }

  @override
  Stream<ReviewEvent> review(ReviewTask task) async* {
    final library = readLibrary();
    final manuscript = library.papers[task.manuscriptId];
    if (manuscript != null && manuscript.demo) {
      yield* sample.review(task);
      return;
    }
    if (manuscript == null || !manuscript.hasFile) {
      throw const BackendMissing('找不到这篇待审稿件的 PDF 原文');
    }
    final settings = readSettings();
    if (!settings.hasModel) {
      throw const BackendMissing('请先在“工具 → 模型与解析”里配置大模型，或由外部 Agent 连入 MCP 提交审阅');
    }
    if (!settings.canSendManuscriptToModel) {
      throw const BackendMissing(
        '待审稿件默认不发往外部模型服务；可在“工具 → 模型与解析”改用本机 Ollama 或开启稿件外发',
      );
    }

    AgentCall logCall(
      AgentTool tool,
      String query,
      int hits,
      Duration elapsed, [
      List<String> papers = const [],
    ]) {
      final call = AgentCall(
        time: DateTime.now(),
        agent: task.agent.isEmpty ? '内置审阅' : task.agent,
        tool: tool.id,
        query: query,
        hits: hits,
        duration: elapsed,
        papers: papers,
      );
      recordCall(call);
      return call;
    }

    // Step 0: Parse manuscript PDF.
    yield ReviewStep(0, reviewSteps[0]);
    final parseWatch = Stopwatch()..start();
    final pages = await loadOrExtractPages(
      manuscript,
      store,
      reader: pdfReader,
    );
    if (pages == null || pages.isEmpty) {
      throw const BackendMissing('无法读取待审稿件的文字层');
    }
    yield ReviewCalled(
      logCall(AgentTool.getPaper, manuscript.title, pages.length, parseWatch.elapsed),
    );

    // Step 1: Extract verifiable statements from the manuscript.
    yield ReviewStep(1, reviewSteps[1]);
    final manuscriptExcerpt = _formatPagesForPrompt(pages, maxChars: 24000);
    final activeChecks = [
      for (final c in task.checks) '${c.name}（${c.label}：${c.detail}）',
    ].join('；');
    final planJson = await llm.completeJson(
      settings: settings,
      system: _reviewExtractSystemPrompt,
      user:
          '稿件标题：${manuscript.title}\n要做的检查：$activeChecks\n\n'
          '稿件逐页原文：\n$manuscriptExcerpt',
    );
    final statements = planJson.list('statements', (s) => s);

    // Step 2: Gather evidence from the library (never including manuscripts).
    yield ReviewStep(2, reviewSteps[2]);
    final worksMap = <String, Paper>{
      for (final p in library.works) p.id: p,
    };
    final allowedIds = <String>{
      for (final p in worksMap.values)
        if (p.state == IndexState.ready &&
            (task.scope.isEmpty || p.collections.any(task.scope.contains)))
          p.id,
    };
    final scopedBase = knowledge.within(allowedIds);

    final gathered = <Json>[];
    for (final stmt in statements.take(12)) {
      final quote = stmt.str('quote').trim();
      final query = stmt.str('query', quote).trim();
      if (query.isEmpty) {
        continue;
      }
      final verifiedMs = quote.isEmpty
          ? null
          : verifyQuoteOnPages(pages, quote, stmt.integer('page', 1));
      final searchWatch = Stopwatch()..start();
      final hits = await search(
        SearchQuery(text: query, limit: 5),
        scopedBase,
      );
      yield ReviewCalled(
        logCall(
          AgentTool.searchEvidence,
          query,
          hits.hits.length,
          searchWatch.elapsed,
          {for (final h in hits.hits) h.item.passage.paperId}.toList(),
        ),
      );
      gathered.add({
        'page': verifiedMs?.page ?? stmt.integer('page', 1).clamp(1, pages.length),
        'section': stmt.str('section'),
        'quote': verifiedMs?.quote ?? '',
        'aspect': stmt.str('aspect'),
        'query': query,
        'evidence': [
          for (final hit in hits.hits)
            {
              'paperId': hit.item.passage.paperId,
              'paper': worksMap[hit.item.passage.paperId]?.shortName ?? '',
              'title': worksMap[hit.item.passage.paperId]?.title ?? '',
              'page': hit.item.passage.page,
              'section': hit.item.passage.section,
              'quote': hit.item.passage.quote,
              'summary': hit.item.text,
            },
        ],
        'claims': [
          for (final cl in hits.claims)
            {
              'text': cl.text,
              'supports': cl.countOf(Stance.supports),
              'qualifies': cl.countOf(Stance.qualifies),
              'refutes': cl.countOf(Stance.refutes),
            },
        ],
      });
    }

    // Step 3 & Step 4: Verify citations/numbers and synthesize findings.
    yield ReviewStep(3, reviewSteps[3]);
    final judgeJson = await llm.completeJson(
      settings: settings,
      system: _reviewJudgeSystemPrompt,
      user:
          '稿件标题：${manuscript.title}\n检查范围：$activeChecks\n\n'
          '稿件摘要与前文摘录：\n${_formatPagesForPrompt(pages, maxChars: 9000)}\n\n'
          '逐条陈述及从本地论文库取到的证据：\n${jsonEncode(gathered)}',
    );

    yield ReviewStep(4, reviewSteps[4]);
    final rawFindings = judgeJson.list('findings', (f) => f);
    for (final (idx, raw) in rawFindings.indexed) {
      final rawQuote = raw.str('quote').trim();
      final verifiedMs = rawQuote.isEmpty
          ? null
          : verifyQuoteOnPages(pages, rawQuote, raw.integer('page', 1));
      final evList = <Evidence>[];
      for (final ev in raw.list('evidence', (e) => e)) {
        final pid = ev.str('paperId', ev.str('paper_id')).trim();
        final evQuote = ev.str('quote').trim();
        if (!allowedIds.contains(pid) || evQuote.isEmpty) {
          continue;
        }
        // Only admit quotes that actually exist in our knowledge base for pid.
        final knownItem = scopedBase.items.firstWhereOrNull(
          (item) =>
              item.passage.paperId == pid && item.passage.quote == evQuote,
        );
        evList.add(
          Evidence(
            stance: ev.choice('stance', Stance.values, Stance.qualifies),
            note: ev.str('note').trim(),
            passage:
                knownItem?.passage ??
                Passage(
                  paperId: pid,
                  quote: evQuote,
                  page: ev.integer('page', 1),
                  section: ev.str('section').trim(),
                ),
          ),
        );
      }
      final finding = Finding(
        id: newId('f$idx'),
        verdict: raw.choice('verdict', Verdict.values, Verdict.doubtful),
        severity: raw.choice('severity', Severity.values, Severity.minor),
        title: raw.str('title', '审阅意见 ${idx + 1}').trim(),
        passage: Passage(
          paperId: manuscript.id,
          quote: verifiedMs?.quote ?? '',
          page:
              verifiedMs?.page ??
              raw.integer('page', 1).clamp(1, pages.length),
          section: raw.str('section').trim(),
        ),
        comment: raw.str('comment').trim(),
        suggestion: raw.str('suggestion').trim(),
        evidence: evList,
      );
      yield ReviewFound(finding);
    }
  }

  // Persistence helpers

  Future<void> _saveOwnKnowledge() async {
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
    required Paper read,
  }) async {
    try {
      final file = _digestFile(digest);
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({'knowledge': knowledge.toJson(), 'read': read.toJson()}),
        flush: true,
      );
      await tmp.rename(file.path);
      _cachedDigests.add(digest);
    } on FileSystemException {
      // Cache is optional optimization.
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

  // Prompt & text utilities

  static List<String> _buildExtractionWindows(List<String> pages) {
    const maxWindowChars = 18000;
    final windows = <String>[];
    final current = StringBuffer();
    for (final (index, page) in pages.indexed) {
      final trimmed = page.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final block = '=== 第 ${index + 1} 页 ===\n$trimmed\n\n';
      if (current.length + block.length > maxWindowChars &&
          current.isNotEmpty) {
        windows.add(current.toString());
        current.clear();
        if (windows.length >= 4) {
          break;
        }
      }
      current.write(block);
    }
    if (current.isNotEmpty && windows.length < 4) {
      windows.add(current.toString());
    }
    return windows.isEmpty ? [formatPagesText(pages)] : windows;
  }

  static String _formatPagesForPrompt(
    List<String> pages, {
    required int maxChars,
  }) {
    final out = StringBuffer();
    for (final (index, page) in pages.indexed) {
      final trimmed = page.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final block = '=== 第 ${index + 1} 页 ===\n$trimmed\n\n';
      if (out.length + block.length > maxChars) {
        final left = maxChars - out.length;
        if (left > 200) {
          out.write(block.substring(0, left));
        }
        break;
      }
      out.write(block);
    }
    return out.toString();
  }

  static Paper? _metadataFromLlm(Paper paper, Json? meta) {
    if (meta == null) {
      return null;
    }
    return Paper(
      id: paper.id,
      title: meta.str('title').trim(),
      authors: meta.strings('authors'),
      year: meta.numeric('year')?.toInt(),
      venue: meta.str('venue').trim(),
      abstract: meta.str('abstract').trim(),
      addedAt: paper.addedAt,
    );
  }

  static String _normalizeConceptId(String rawId, String fallback) {
    final base = (rawId.trim().isNotEmpty ? rawId : fallback)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.isEmpty) {
      return '';
    }
    return base.startsWith('k-') ? base : 'k-$base';
  }

  static List<Passage> _findFullTextPassages(
    String paperId,
    List<String> pages,
    String question, {
    required Set<String> alreadyQuoted,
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
        if (clean.length < 24 ||
            clean.length > 360 ||
            alreadyQuoted.contains(clean)) {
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

  static String _buildExtractionUserPrompt({
    required Paper paper,
    required String windowText,
    required bool isFirstWindow,
    required List<Concept> existingConcepts,
    required List<Claim> existingClaims,
  }) => [
    '论文当前题录：标题="${paper.title}"，作者="${paper.authors.join(', ')}"，年份=${paper.year ?? '未知'}',
    if (existingConcepts.isNotEmpty)
      '库内已有概念（能复用 id 就直接复用）：'
          '${jsonEncode([for (final c in existingConcepts) {'id': c.id, 'name': c.name, 'english': c.english}])}',
    if (existingClaims.isNotEmpty)
      '库内已有跨论文论断（若本篇支持、限定或反驳其中某条，请复用其 id 和 text）：'
          '${jsonEncode([for (final cl in existingClaims) {'id': cl.id, 'text': cl.text, 'topic': cl.topic}])}',
    if (!isFirstWindow) '注意：这是该论文的后续页面，metadata 与 summary 留空即可。',
    '以下是按 PDF 页码标注的原文：\n$windowText',
  ].join('\n\n');

  static const _extractionSystemPrompt = '''
你是严谨的学术文献知识库构建器。请从输入的论文逐页文本中抽取可核查的知识，严格输出单个 JSON 对象（不要加额外解释）：
{
  "summary": "一句话中文说明这篇论文做了什么与核心结论",
  "metadata": {
    "title": "论文真实标题（仅在原文明确写出时填）",
    "authors": ["作者1", "作者2"],
    "year": 2024,
    "venue": "期刊或会议名",
    "abstract": "原文摘要（若本段包含）"
  },
  "concepts": [
    {"id": "k-slug", "name": "中文术语名", "english": "English term", "definition": "中文简明定义", "aliases": ["别名"]}
  ],
  "links": [
    {"from": "k-a", "to": "k-b", "label": "中文关系谓词"}
  ],
  "items": [
    {
      "kind": "problem|definition|method|data|result|limitation",
      "text": "一句准确的中文概括（保留具体条件与数值）",
      "quote": "必须从输入原文中逐字照抄的一两句原话，不得改写或跨页拼接",
      "page": 1,
      "section": "章节标题",
      "concepts": ["k-slug"]
    }
  ],
  "claims": [
    {
      "id": "复用已有论断 id 或留空",
      "text": "多篇论文可共同讨论的中文论断命题",
      "topic": "所属主题",
      "evidence": [
        {"stance": "supports|qualifies|refutes", "note": "条件或对比说明", "quote": "逐字原句", "page": 1, "section": "章节"}
      ]
    }
  ]
}
铁律：
1. 每条 quote 必须逐字取自对应 `=== 第 N 页 ===` 下的原文，不跨页、不增删词句；程序会在该页做逐字比对，对不上的条目会被丢弃。
2. page 必须是 `=== 第 N 页 ===` 里的 N（从 1 数起的 PDF 页码），不是论文印在页脚的期刊页码。
3. 给人看的 text、summary、definition、note 一律用准确简练的中文；quote 保留原文语言。''';

  static const _reviewExtractSystemPrompt = '''
你是学术审稿取证规划器。请通读待审稿件各页，挑出最需要核查的陈述（论断、引用文献说法、关键数字一致性、方法缺失或相关工作遗漏），严格输出 JSON：
{
  "statements": [
    {
      "page": 1,
      "section": "章节名",
      "quote": "从稿件该页逐字摘录的一句原话（不跨页）",
      "aspect": "claims|citations|numbers|novelty|methods",
      "query": "用于在本地论文知识库中检索正反面证据的精炼检索词（中英文关键词皆可）"
    }
  ]
}
最多挑出 10 条最要紧的陈述；quote 必须逐字来自对应页。''';

  static const _reviewJudgeSystemPrompt = '''
你是严谨的学术论文审稿人，只依据稿件原文和给出的本地论文库证据给出可核对的审阅意见。严格输出 JSON：
{
  "findings": [
    {
      "verdict": "contradicted|inconsistent|doubtful|uncited|supported",
      "severity": "major|minor|note",
      "title": "简短中文标题（如：退移率增长幅度与所引证据不符）",
      "page": 1,
      "section": "稿件章节",
      "quote": "稿件中的逐字原句",
      "comment": "具体、克制的中文审阅意见，指明稿件原话与库内哪篇证据一致、有条件限定或相矛盾，或稿件前后数字哪里不一致",
      "suggestion": "可操作的修改建议",
      "evidence": [
        {"paperId": "库内论文 id", "stance": "supports|qualifies|refutes", "page": 1, "section": "章节", "quote": "原封不动引用输入证据里的 quote", "note": "简短中文说明"}
      ]
    }
  ]
}
铁律：
1. 绝不编造库内不存在的论文或原句；evidence 里的 paperId 和 quote 必须来自输入给你的库内证据列表。
2. 库内没有查到证据不等于结论错误，若只是缺少引用可标 uncited 或 doubtful，不要妄断为 contradicted。''';
}
