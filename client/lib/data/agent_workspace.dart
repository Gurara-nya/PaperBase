import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;

import '../model/model.dart';
import '../state/library.dart' show Library;
import 'agent_config.dart';
import 'backend.dart' show reviewSteps;
import 'importer.dart' show newId;
import 'pdf_extractor.dart';
import 'pdf_source.dart';
import 'settings.dart';
import 'store.dart';

const _managedMarker = '<!-- paperbase-managed -->';

/// Structured payload delivered by an external agent via `index/inbox/*.json`
/// or the `save_paper_knowledge` MCP tool.
class AgentKnowledgeSubmission {
  const AgentKnowledgeSubmission({
    required this.paperId,
    required this.knowledge,
    this.read,
  });

  final String paperId;
  final KnowledgeBase knowledge;
  final Paper? read;
}

/// Keeps the library folder self-describing for external coding/research agents
/// (`AGENTS.md`, `index/manifest.json`, `index/inbox/`) and builds ready-to-use
/// briefs telling an external agent where every file is.
abstract final class AgentWorkspace {
  static File agentsGuideFile(LibraryStore store) =>
      File(p.join(store.root.path, 'AGENTS.md'));

  static File manifestFile(LibraryStore store) =>
      File(p.join(store.root.path, 'index', 'manifest.json'));

  static Directory inboxDir(LibraryStore store) =>
      Directory(p.join(store.root.path, 'index', 'inbox'));

  static Directory inboxDoneDir(LibraryStore store) =>
      Directory(p.join(store.root.path, 'index', 'inbox', 'done'));

  /// Writes `index/manifest.json` and `AGENTS.md` so any external agent pointed
  /// at the library folder immediately knows every PDF path, page-text path,
  /// pending queue item, manuscript, and write-back contract.
  static Future<void> writeManifestAndGuide({
    required LibraryStore store,
    required Library library,
    required AppSettings settings,
    required KnowledgeBase ownKnowledge,
  }) async {
    final root = store.root.path;
    await inboxDir(store).create(recursive: true);

    final itemCounts = <String, int>{};
    for (final item in ownKnowledge.items) {
      final pid = item.passage.paperId;
      itemCounts[pid] = (itemCounts[pid] ?? 0) + 1;
    }

    final nonDemoWorks = [
      for (final paper in library.works)
        if (!paper.demo) paper,
    ]..sort((a, b) => b.addedAt.compareTo(a.addedAt));

    final pendingPapers = <Json>[];
    final allPapers = <Json>[];
    for (final paper in nonDemoWorks) {
      final pdfPath = pdfPathOf(paper, store);
      final txtFile = textCacheFile(store, paper.id);
      final hasTxt = await txtFile.exists();
      final count = itemCounts[paper.id] ?? 0;
      final row = <String, dynamic>{
        'id': paper.id,
        'title': paper.title,
        'authors': paper.authors,
        if (paper.year != null) 'year': paper.year,
        if (paper.venue.isNotEmpty) 'venue': paper.venue,
        if (paper.doi.isNotEmpty) 'doi': paper.doi,
        if (paper.arxiv.isNotEmpty) 'arxiv': paper.arxiv,
        'state': paper.state.name,
        if (paper.stateNote.isNotEmpty) 'state_note': paper.stateNote,
        'pdf_path': ?pdfPath,
        'text_path': txtFile.path,
        'text_extracted': hasTxt,
        'knowledge_items': count,
        'collections': paper.collections,
      };
      allPapers.add(row);
      if (paper.hasFile &&
          (paper.state == IndexState.waiting ||
              (paper.state == IndexState.ready && count == 0))) {
        pendingPapers.add(row);
      }
    }

    final manuscripts = <Json>[];
    for (final ms in library.papers.values.where(
      (entry) => !entry.demo && entry.kind == PaperKind.manuscript,
    )) {
      final pdfPath = pdfPathOf(ms, store);
      final txtFile = textCacheFile(store, ms.id);
      manuscripts.add({
        'id': ms.id,
        'title': ms.title,
        'pages': ms.pages,
        'pdf_path': ?pdfPath,
        'text_path': txtFile.path,
        'text_extracted': await txtFile.exists(),
      });
    }

    final manifest = <String, dynamic>{
      'version': 1,
      'updated_at': DateTime.now().toIso8601String(),
      'library_root': root,
      'agents_guide': agentsGuideFile(store).path,
      'library_json': p.join(root, 'library.json'),
      'knowledge_json': p.join(root, 'index', 'knowledge.json'),
      'text_dir': p.join(root, 'index', 'text'),
      'inbox_dir': inboxDir(store).path,
      'mcp_endpoint': settings.agentAccess
          ? agentUrlOf(settings.agentPort)
          : null,
      'collections': [
        for (final col in library.collections)
          if (!col.demo) {'id': col.id, 'name': col.name, 'note': col.note},
      ],
      'pending_papers': pendingPapers,
      'manuscripts': manuscripts,
      'papers': allPapers,
    };

    final mf = manifestFile(store);
    await mf.parent.create(recursive: true);
    final mfTmp = File('${mf.path}.tmp');
    await mfTmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
      flush: true,
    );
    await mfTmp.rename(mf.path);

    final guide = agentsGuideFile(store);
    if (await guide.exists()) {
      final firstLine = (await guide.readAsString()).split('\n').first.trim();
      if (firstLine != _managedMarker) {
        return;
      }
    }
    final guideTmp = File('${guide.path}.tmp');
    await guideTmp.writeAsString(
      _renderAgentsMarkdown(
        root: root,
        settings: settings,
        pendingPapers: pendingPapers,
        manuscripts: manuscripts,
      ),
      flush: true,
    );
    await guideTmp.rename(guide.path);
  }

  static String _renderAgentsMarkdown({
    required String root,
    required AppSettings settings,
    required List<Json> pendingPapers,
    required List<Json> manuscripts,
  }) {
    final buf = StringBuffer()
      ..writeln(_managedMarker)
      ..writeln('# PaperBase 外部 Agent 操作指南')
      ..writeln()
      ..writeln('PaperBase 本身不内置大模型推理；所有论文知识抽取、跨文献查证与待审稿件审阅都交由外部 Agent（如 Claude Code、Codex、Antigravity 等）按本目录中的文件或本地 MCP 接口完成。')
      ..writeln()
      ..writeln('## 1. 文件都在哪里')
      ..writeln()
      ..writeln('- **文库根目录**：`$root`')
      ..writeln('- **实时机器清单（先读这个）**：`${p.join(root, 'index', 'manifest.json')}`（列出全部论文 ID、PDF 绝对路径、逐页纯文本路径、待整理队列与待审稿件）')
      ..writeln('- **论文 PDF 原文**：`${p.join(root, 'papers')}`（若某篇是“只记原位置”，以 `manifest.json` 里的 `pdf_path` 为准）')
      ..writeln('- **逐页纯文本（PDFium 已自动提取）**：`${p.join(root, 'index', 'text', '<paper_id>.txt')}`，每页前有一行 `=== 第 N 页 ===`（`N` 为从 1 起算的 PDF 物理页码）')
      ..writeln('- **结构化知识库**：`${p.join(root, 'index', 'knowledge.json')}`（一条 JSON 记录占一行，可直接按行检索）')
      ..writeln('- **外部 Agent 回写投递箱（推荐）**：`${p.join(root, 'index', 'inbox')}`（往里面放 `.json` 文件即可，PaperBase 开着会自动热加载、逐句核对页码原句并归档到 `inbox/done/`；关着则在下次启动时自动合并）')
      ..writeln('- **本地 MCP 服务（PaperBase 桌面端开启时）**：`${agentUrlOf(settings.agentPort)}`（密钥在应用“工具 → Agent 接入”里创建）')
      ..writeln()
      ..writeln('> **重要**：PaperBase 运行时由应用自己维护 `library.json` 与 `settings.json`，请勿直接覆盖写这两个文件；回写知识、题录补全、审阅意见或笔记请放进 `index/inbox/*.json` 或调用 MCP 工具。')
      ..writeln();

    if (pendingPapers.isNotEmpty) {
      buf
        ..writeln('## 2. 当前待抽取知识的论文（${pendingPapers.length} 篇）')
        ..writeln();
      for (final row in pendingPapers.take(30)) {
        buf.writeln(
          '- `${row['id']}` **${row['title']}**\n'
          '  - 逐页文本：`${row['text_path']}`\n'
          '  - PDF 原文：`${row['pdf_path'] ?? '无'}`',
        );
      }
      if (pendingPapers.length > 30) {
        buf.writeln('- …其余 ${pendingPapers.length - 30} 篇见 `index/manifest.json` 的 `pending_papers`。');
      }
      buf.writeln();
    }

    if (manuscripts.isNotEmpty) {
      buf
        ..writeln('## 3. 当前待审稿件（绝不当作库内证据）')
        ..writeln();
      for (final ms in manuscripts) {
        buf.writeln(
          '- `${ms['id']}` **${ms['title']}**\n'
          '  - 逐页文本：`${ms['text_path']}`\n'
          '  - PDF 原文：`${ms['pdf_path'] ?? '无'}`',
        );
      }
      buf.writeln();
    }

    buf
      ..writeln('## 4. 回写格式（放入 `index/inbox/<任意名字>.json`）')
      ..writeln()
      ..writeln('### 4.1 提交单篇或多篇论文的知识抽取结果')
      ..writeln('```json')
      ..writeln('''{
  "papers": [
    {
      "paper_id": "p-xxx",
      "summary": "一句话中文概括这篇论文做了什么与核心结论",
      "metadata": {
        "title": "真实标题（仅需补缺时填）",
        "authors": ["First Last"],
        "year": 2025,
        "venue": "期刊或会议",
        "abstract": "原文摘要"
      },
      "concepts": [
        {"id": "k-slug", "name": "中文概念名", "english": "English term", "definition": "中文定义", "aliases": ["别名"]}
      ],
      "links": [
        {"from": "k-a", "to": "k-b", "label": "中文关系"}
      ],
      "items": [
        {
          "kind": "problem|definition|method|data|result|limitation",
          "text": "准确简练的中文概括（保留条件与数字）",
          "quote": "从该页逐字照抄的一两句原文，不跨页、不改写",
          "page": 1,
          "section": "章节名",
          "concepts": ["k-slug"]
        }
      ],
      "claims": [
        {
          "id": "可复用已有论断 id 或留空",
          "text": "跨论文共同讨论的中文论断命题",
          "topic": "所属主题",
          "evidence": [
            {"stance": "supports|qualifies|refutes", "note": "条件说明", "quote": "逐字原句", "page": 1, "section": "章节"}
          ]
        }
      ]
    }
  ]
}''')
      ..writeln('```')
      ..writeln()
      ..writeln('### 4.2 提交待审稿件的审阅报告')
      ..writeln('```json')
      ..writeln('''{
  "reviews": [
    {
      "manuscript_id": "p-稿件id",
      "title": "稿件审阅标题",
      "agent": "你的 Agent 名称",
      "findings": [
        {
          "verdict": "contradicted|inconsistent|doubtful|uncited|supported",
          "severity": "major|minor|note",
          "title": "问题简短标题",
          "page": 1,
          "section": "稿件章节",
          "quote": "稿件中的逐字原句",
          "comment": "中文审阅意见",
          "suggestion": "可操作的修改建议",
          "evidence": [
            {"paper_id": "库内论文id", "stance": "supports|qualifies|refutes", "page": 2, "section": "章节", "quote": "库内论文该页逐字原句", "note": "对照说明"}
          ]
        }
      ]
    }
  ]
}''')
      ..writeln('```')
      ..writeln()
      ..writeln('## 5. 质量铁律')
      ..writeln()
      ..writeln('1. **原句逐字照抄**：PaperBase 会在 PDF 物理第 `page` 页（从 1 起算）做逐字比对，无法在原文定位的 `quote` 会被自动剔除。')
      ..writeln('2. **原句不跨页**，一两句话即可；给人看的 `text`、`summary`、`note` 用中文，`quote` 保留原文语言。')
      ..writeln('3. **待审稿件隔离**：`manuscript` 仅用于被审阅，绝不能写入知识库或当作证据引用。')
      ..writeln('4. **没有就说没有**：库内未查到只说明论文库尚未收录，不能编造出处。');
    return buf.toString();
  }

  /// Parses and quote-verifies one paper's knowledge payload from an agent.
  static AgentKnowledgeSubmission parsePaperSubmission({
    required Json raw,
    required Paper? target,
    required List<String>? pages,
    required KnowledgeBase existingOwn,
  }) {
    final paperId = raw.str('paper_id', raw.str('paperId')).trim();
    final extractedConcepts = <String, Concept>{
      for (final c in existingOwn.concepts) c.id: c,
    };
    for (final cJson in raw.list('concepts', (c) => c)) {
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
    final extractedLinks = <ConceptLink>[
      for (final lJson in raw.list('links', (l) => l))
        if (lJson.str('from').trim().isNotEmpty &&
            lJson.str('to').trim().isNotEmpty &&
            lJson.str('label').trim().isNotEmpty)
          ConceptLink(
            from: lJson.str('from').trim(),
            to: lJson.str('to').trim(),
            label: lJson.str('label').trim(),
          ),
    ];

    final extractedItems = <KnowledgeItem>[];
    for (final iJson in raw.list('items', (i) => i)) {
      final text = iJson.str('text').trim();
      final rawQuote = iJson.str('quote').trim();
      final rawPage = iJson.integer('page', 1);
      if (text.isEmpty || rawQuote.isEmpty) {
        continue;
      }
      final verified = pages != null && pages.isNotEmpty
          ? verifyQuoteOnPages(pages, rawQuote, rawPage)
          : (page: rawPage, quote: rawQuote);
      if (verified == null) {
        continue;
      }
      extractedItems.add(
        KnowledgeItem(
          id: iJson.str('id').trim().isNotEmpty
              ? iJson.str('id').trim()
              : '$paperId#${extractedItems.length + 1}',
          kind: iJson.choice(
            'kind',
            KnowledgeKind.values,
            KnowledgeKind.result,
          ),
          text: text,
          passage: Passage(
            paperId: paperId,
            quote: verified.quote,
            page: verified.page,
            section: iJson.str('section').trim(),
          ),
          concepts: [
            for (final cid in iJson.strings('concepts'))
              if (extractedConcepts.containsKey(cid)) cid,
          ],
        ),
      );
    }

    final extractedClaims = <Claim>[];
    for (final clJson in raw.list('claims', (c) => c)) {
      final claimText = clJson.str('text').trim();
      final verifiedEv = <Evidence>[];
      for (final evJson in clJson.list('evidence', (e) => e)) {
        final rawQuote = evJson.str('quote').trim();
        final rawPage = evJson.integer('page', 1);
        if (rawQuote.isEmpty) {
          continue;
        }
        final verified = pages != null && pages.isNotEmpty
            ? verifyQuoteOnPages(pages, rawQuote, rawPage)
            : (page: rawPage, quote: rawQuote);
        if (verified != null) {
          verifiedEv.add(
            Evidence(
              stance: evJson.choice('stance', Stance.values, Stance.supports),
              note: evJson.str('note').trim(),
              passage: Passage(
                paperId: paperId,
                quote: verified.quote,
                page: verified.page,
                section: evJson.str('section').trim(),
              ),
            ),
          );
        }
      }
      if (claimText.isNotEmpty && verifiedEv.isNotEmpty) {
        final existing = existingOwn.claims.firstWhereOrNull(
          (c) => c.id == clJson.str('id') || c.text.trim() == claimText,
        );
        extractedClaims.add(
          Claim(
            id: existing?.id ??
                (clJson.str('id').trim().isNotEmpty
                    ? clJson.str('id').trim()
                    : newId('cl')),
            text: existing?.text ?? claimText,
            topic: clJson.str('topic', existing?.topic ?? '').trim(),
            evidence: verifiedEv,
          ),
        );
      }
    }

    final extractedTies = <PaperTie>[
      for (final tJson in raw.list('ties', (t) => t))
        if (tJson.str('from').trim().isNotEmpty &&
            tJson.str('to').trim().isNotEmpty &&
            tJson.str('note').trim().isNotEmpty)
          PaperTie(
            from: tJson.str('from').trim(),
            to: tJson.str('to').trim(),
            note: tJson.str('note').trim(),
          ),
    ];

    final usedConcepts = <String>{
      for (final item in extractedItems) ...item.concepts,
    };
    final knowledge = KnowledgeBase(
      items: extractedItems,
      concepts: [
        for (final entry in extractedConcepts.entries)
          if (usedConcepts.contains(entry.key) || extractedItems.isEmpty)
            entry.value,
      ],
      links: [
        for (final link in extractedLinks)
          if (extractedConcepts.containsKey(link.from) &&
              extractedConcepts.containsKey(link.to))
            link,
      ],
      claims: extractedClaims,
      ties: extractedTies,
    );

    final meta = raw.object('metadata');
    final summary = raw.str('summary').trim();
    Paper? read;
    if (meta != null || summary.isNotEmpty) {
      read = Paper(
        id: paperId,
        title: meta?.str('title').trim() ?? '',
        authors: meta?.strings('authors') ?? const [],
        year: meta?.numeric('year')?.toInt(),
        venue: meta?.str('venue').trim() ?? '',
        doi: meta?.str('doi').trim() ?? '',
        arxiv: meta?.str('arxiv').trim() ?? '',
        abstract: meta?.str('abstract').trim() ?? '',
        summary: summary,
        addedAt: target?.addedAt ?? DateTime.now(),
      );
    }

    return AgentKnowledgeSubmission(
      paperId: paperId,
      knowledge: knowledge,
      read: read,
    );
  }

  static ReviewTask? parseReviewSubmission(Json raw, Library library, {String fallbackAgent = '外部 Agent'}) {
    final manuscriptId = raw.str('manuscript_id', raw.str('manuscriptId')).trim();
    final manuscripts = [
      for (final p in library.papers.values)
        if (p.kind == PaperKind.manuscript) p,
    ];
    final manuscript = manuscriptId.isNotEmpty
        ? library.papers[manuscriptId]
        : manuscripts.firstOrNull;
    final rawFindings = raw.list('findings', (f) => f);
    if (rawFindings.isEmpty) {
      return null;
    }
    final targetId = manuscript?.id ?? manuscriptId;
    final worksMap = <String, Paper>{
      for (final p in library.works) p.id: p,
    };
    final title = raw.str('title').trim().isNotEmpty
        ? raw.str('title').trim()
        : '${manuscript?.title ?? '外部稿件'} 审阅';
    final findings = <Finding>[
      for (final (index, item) in rawFindings.indexed)
        Finding(
          id: item.str('id', newId('f$index')),
          verdict: item.choice('verdict', Verdict.values, Verdict.doubtful),
          severity: item.choice('severity', Severity.values, Severity.minor),
          title: item.str('title', '意见 ${index + 1}'),
          passage: Passage(
            paperId: targetId,
            quote: item.str('quote'),
            page: item.integer('page', 1),
            section: item.str('section'),
          ),
          comment: item.str('comment'),
          suggestion: item.str('suggestion'),
          evidence: [
            for (final ev in item.list('evidence', (e) => e))
              if (worksMap.containsKey(
                ev.str('paperId', ev.str('paper_id')),
              ))
                Evidence(
                  stance: ev.choice('stance', Stance.values, Stance.qualifies),
                  note: ev.str('note'),
                  passage: Passage(
                    paperId: ev.str('paperId', ev.str('paper_id')),
                    quote: ev.str('quote'),
                    page: ev.integer('page', 1),
                    section: ev.str('section'),
                  ),
                ),
          ],
        ),
    ];
    return ReviewTask(
      id: raw.str('id').trim().isNotEmpty ? raw.str('id').trim() : newId('r'),
      title: title,
      manuscriptId: targetId,
      createdAt: DateTime.now(),
      agent: raw.str('agent', fallbackAgent),
      checks: const {
        ReviewCheck.claims,
        ReviewCheck.citations,
        ReviewCheck.numbers,
      },
      status: ReviewStatus.done,
      step: reviewSteps.length,
      findings: findings,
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

  // Ready-to-copy external Agent briefs

  static String libraryBrief(
    LibraryStore store,
    AppSettings settings,
  ) => [
    'PaperBase 本地论文知识库位置：${store.root.path}',
    '- 操作说明与回写规范：${agentsGuideFile(store).path}',
    '- 全部论文清单与文件路径：${manifestFile(store).path}',
    '- 结构化知识库（逐行 JSON）：${p.join(store.root.path, 'index', 'knowledge.json')}',
    '- 逐页纯文本目录：${p.join(store.root.path, 'index', 'text')}',
    '- 回写投递目录（放入 .json 自动热加载）：${inboxDir(store).path}',
    if (settings.agentAccess)
      '- 本地 MCP 接口：${agentUrlOf(settings.agentPort)}',
  ].join('\n');

  static String indexingBrief(
    LibraryStore store,
    List<Paper> waiting,
  ) {
    final targets = waiting.where((entry) => !entry.demo).toList();
    return [
      '请按 ${agentsGuideFile(store).path} 的格式与原句核验规范，为以下 ${targets.length} 篇新导入论文抽取题录、一句话概括、知识条目与论断证据，并将结果写成 JSON 投递到 ${inboxDir(store).path}（或调用 PaperBase 本地 MCP 的 save_paper_knowledge 工具）：',
      '',
      for (final paper in targets.take(25))
        '- [${paper.id}] ${paper.title}\n'
            '  逐页文本：${textCacheFile(store, paper.id).path}\n'
            '  PDF 原文：${pdfPathOf(paper, store) ?? '无'}',
      if (targets.length > 25)
        '…其余 ${targets.length - 25} 篇详见 ${manifestFile(store).path} 的 pending_papers。',
    ].join('\n');
  }

  static String reviewBrief({
    required LibraryStore store,
    required Paper manuscript,
    required Set<ReviewCheck> checks,
    required List<Collection> scopeCollections,
  }) {
    final checkText = [
      for (final c in checks) '${c.label}（${c.detail}）',
    ].join('；');
    final scopeText = scopeCollections.isEmpty
        ? '全部已整理文库'
        : [for (final c in scopeCollections) '${c.name} (${c.id})'].join('、');
    return [
      '请基于 PaperBase 本地论文库审阅以下待审稿件，先阅读 ${agentsGuideFile(store).path}，只引用本地文库中能逐字核对的原文证据，完成后将审阅 JSON 投递到 ${inboxDir(store).path}（或调用本地 MCP 的 submit_review 工具）：',
      '',
      '- 待审稿件 ID：${manuscript.id}',
      '- 稿件标题：${manuscript.title}',
      '- 稿件 PDF 路径：${pdfPathOf(manuscript, store) ?? '内置示例'}',
      '- 稿件逐页文本：${textCacheFile(store, manuscript.id).path}',
      '- 检查项目：$checkText',
      '- 取证范围：$scopeText',
      '- 文库知识索引：${p.join(store.root.path, 'index', 'knowledge.json')}',
    ].join('\n');
  }

  static String paperLocationBrief(LibraryStore store, Paper paper) => [
    '论文 ID：${paper.id}',
    '标题：${paper.title}',
    if (pdfPathOf(paper, store) case final pdf?) 'PDF 路径：$pdf',
    '逐页文本：${textCacheFile(store, paper.id).path}',
    '文库指南：${agentsGuideFile(store).path}',
  ].join('\n');
}
