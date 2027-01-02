import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/agent_workspace.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/passages.dart';
import '../../widgets/remote_analyze_sheet.dart';
import '../overview/status_card.dart' show ShareBar;

/// What the backend has drawn from one paper, sorted by what it is about.
class PaperKnowledge extends ConsumerWidget {
  const PaperKnowledge({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final base = ref.watch(knowledgeProvider);
    final items = [
      for (final item in base.items)
        if (item.passage.paperId == paper.id) item,
    ];
    final names = {
      for (final concept in base.concepts) concept.id: concept.name,
    };
    return SpringSwap(
      child: items.isEmpty
          ? _Pending(
              key: ValueKey(paper.state.isBusy ? null : paper.state),
              paper: paper,
            )
          : MotionColumn(
              key: const ValueKey('items'),
              gap: 18,
              children: [
                for (final kind in KnowledgeKind.values)
                  if (items.any((item) => item.kind == kind))
                    Stretch(
                      key: ValueKey(kind),
                      title: kind.label,
                      trailing: kind == items.first.kind && paper.demo
                          ? const DemoMark()
                          : null,
                      child: Column(
                        spacing: 8,
                        children: [
                          for (final item in items)
                            if (item.kind == kind)
                              KnowledgeTile(item: item, names: names),
                        ],
                      ),
                    ),
              ],
            ),
    );
  }
}

/// A statement with the passage behind it, which opens there.
class KnowledgeTile extends ConsumerWidget {
  const KnowledgeTile({
    super.key,
    required this.item,
    required this.names,
    this.namesPaper = false,
  });

  final KnowledgeItem item;

  /// Concept names by id.
  final Map<String, String> names;
  final bool namesPaper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    return Block(
      padding: ReadingLayout.row,
      radius: ReadingLayout.cardRadius,
      onPressed: () =>
          readPaper(context, ref, item.passage.paperId, passage: item.passage),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 11,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: GlyphIcon(
              kindGlyphOf(item.kind),
              size: 18,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          Expanded(
            child: TextColumn(
              spacing: 5,
              children: [
                Text(item.text, style: AppTextStyle.subheadline.of(context)),
                Text(
                  '“${item.passage.quote}”',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
                ChangingText(
                  [
                    if (namesPaper)
                      ref
                              .watch(paperProvider(item.passage.paperId))
                              ?.shortName ??
                          '',
                    '第 ${item.passage.page} 页',
                    if (item.passage.section.isNotEmpty) item.passage.section,
                    for (final id in item.concepts) ?names[id],
                  ].where((part) => part.isNotEmpty).join(' · '),
                  maxLines: null,
                  style: AppTextStyle.caption1
                      .of(context)
                      .toTabular
                      .copyWith(color: colorScheme.onSurfaceVariant.opacity80),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Pending extends ConsumerWidget {
  const _Pending({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final backend = ref.watch(backendProvider);
    final able = backend.canIndex(paper);
    final waitsBackend = backend.missing.contains(BackendPart.indexing);
    final nasReady = ref.watch(
      settingsProvider.select((s) => s.nasEnabled && s.hasNasEndpoint),
    );
    final activeRemoteJob = ref.watch(
      remoteAgentProvider.select(
        (s) => paper.demo ? null : s.activeJobForPaper(paper.id),
      ),
    );
    if (activeRemoteJob != null) {
      return RemoteJobCard(
        job: activeRemoteJob,
        onTap: () => unawaited(
          showRemoteJobDetailSheet(context, ref, activeRemoteJob.id),
        ),
      );
    }
    if (paper.state.isBusy) {
      final share = ref.watch(
        queueProvider.select(
          (state) => state.current == paper.id ? state.share : 0.0,
        ),
      );
      return Block(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            SpringSwap(
              child: Text(
                paper.state.label,
                key: ValueKey(paper.state),
                style: AppTextStyle.subheadline.of(context, emphasized: true),
              ),
            ),
            ShareBar(value: share),
          ],
        ),
      );
    }
    final (glyph, text) = switch (paper.state) {
      IndexState.failed => (
        AppGlyphs.warning,
        paper.stateNote.isEmpty ? '解析没有成功' : paper.stateNote,
      ),
      IndexState.noFile => (AppGlyphs.importFile, '没有原文，抽不出知识'),
      IndexState.ready => (PaperGlyphs.lightbulb, '没有从这篇论文里抽出条目'),
      _ when able => (
        PaperGlyphs.lightbulb,
        '还没有整理。整理后这里会列出问题、方法、结果和局限，每条都能点回原文',
      ),
      _ when waitsBackend => (
        PaperGlyphs.flask,
        '后端接入后，这里会列出从原文抽取的问题、方法、结果和局限，每条都能点回原文',
      ),
      _ => (
        PaperGlyphs.robot,
        '逐页文本已就绪，把文库交给外部 Agent 抽取后，这里会列出问题、方法、结果和局限',
      ),
    };
    final canRemoteAnalyze =
        nasReady &&
        !paper.demo &&
        paper.kind != PaperKind.manuscript &&
        paper.hasFile;
    final canCopyToAgent =
        !able &&
        !waitsBackend &&
        readsFolders &&
        paper.hasFile &&
        !paper.demo &&
        paper.state != IndexState.ready &&
        paper.state != IndexState.failed;
    return EmptyNote(
      glyph: glyph,
      text: text,
      action: paper.hasFile && able
          ? TonalButton(
              label: '现在整理',
              onPressed: () => processPapers(ref, [paper]),
            )
          : (canRemoteAnalyze || canCopyToAgent)
          ? Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canRemoteAnalyze)
                  TonalButton(
                    glyph: PaperGlyphs.robot,
                    label: '远程 Agent 解析',
                    onPressed: () => unawaited(
                      showRemoteAnalyzeSheet(context, ref, [paper]),
                    ),
                  ),
                if (canCopyToAgent)
                  TonalButton(
                    glyph: AppGlyphs.copy,
                    label: '复制抽取指令给 Agent',
                    onPressed: () => unawaited(
                      copyText(
                        AgentWorkspace.paperLocationBrief(
                          ref.read(storeProvider),
                          paper,
                        ),
                        message: '已复制这篇论文的路径与抽取说明',
                      ),
                    ),
                  ),
              ],
            )
          : null,
    );
  }
}

/// How a paper stands among the others: who it cites, who cites it, which
/// claims it speaks to, what is close to it.
class PaperRelations extends ConsumerWidget {
  const PaperRelations({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final base = ref.watch(knowledgeProvider);
    final cited = [
      for (final mention in paper.mentions)
        if (library.papers.containsKey(mention.paperId)) mention,
    ];
    final citing =
        [
          for (final other in library.papers.values)
            for (final mention in other.mentions)
              if (mention.paperId == paper.id)
                Passage(
                  paperId: other.id,
                  quote: mention.quote,
                  page: mention.page,
                ),
        ]..sort(
          (a, b) => (library.papers[b.paperId]!.year ?? 0).compareTo(
            library.papers[a.paperId]!.year ?? 0,
          ),
        );
    int papersIn(Iterable<String> ids) => ids.toSet().length;
    final claims = [
      for (final claim in base.claims)
        for (final evidence in claim.evidence)
          if (evidence.passage.paperId == paper.id) (claim, evidence),
    ];
    final asked = ref.watch(similarProvider(paper.id));
    final similar = asked.value ?? const <Similar>[];
    return MotionColumn(
      gap: 18,
      children: [
        if (cited.isEmpty &&
            citing.isEmpty &&
            claims.isEmpty &&
            similar.isEmpty)
          EmptyNote(
            key: ValueKey(asked.isLoading ? 'looking' : 'empty'),
            glyph: PaperGlyphs.graph,
            text: asked.isLoading ? '正在找它和库内其他论文的联系' : '还没有找到它和库内其他论文的联系',
          ),
        if (claims.isNotEmpty)
          Stretch(
            key: const ValueKey('claims'),
            title: '它对这些论断的态度',
            child: MotionColumn(
              gap: 8,
              children: [
                for (final (claim, evidence) in claims)
                  PassageTile(
                    key: ValueKey((claim.id, evidence.passage.quote)),
                    passage: evidence.passage,
                    stance: evidence.stance,
                    note: claim.text,
                    namesPaper: false,
                    level: SurfaceLevel.card,
                  ),
              ],
            ),
          ),
        if (cited.isNotEmpty)
          Stretch(
            key: const ValueKey('cited'),
            title: '引用了库内 ${papersIn(cited.map((entry) => entry.paperId))} 篇',
            child: Unfolding(
              first: 5,
              children: [
                for (final mention in cited)
                  _Mention(
                    key: ValueKey((mention.paperId, mention.quote)),
                    from: paper,
                    mention: mention,
                  ),
              ],
            ),
          ),
        if (citing.isNotEmpty)
          Stretch(
            key: const ValueKey('citing'),
            title: '被库内 ${papersIn(citing.map((entry) => entry.paperId))} 篇引用',
            child: Unfolding(
              first: 5,
              children: [
                for (final passage in citing)
                  PassageTile(
                    key: ValueKey((passage.paperId, passage.quote)),
                    passage: passage,
                    level: SurfaceLevel.card,
                  ),
              ],
            ),
          ),
        if (similar.isNotEmpty)
          Stretch(
            key: const ValueKey('similar'),
            title: '相近的论文',
            trailing: paper.demo ? const DemoMark() : null,
            child: MotionColumn(
              gap: 8,
              children: [
                for (final entry in similar.take(6))
                  if (library.papers[entry.paperId] case final other?)
                    _Similar(
                      key: ValueKey(other.id),
                      paper: other,
                      score: entry.score,
                      reason: entry.reason,
                    ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Mention extends ConsumerWidget {
  const _Mention({super.key, required this.from, required this.mention});

  final Paper from;
  final Mention mention;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = ref.watch(paperProvider(mention.paperId));
    return PassageTile(
      passage: Passage(
        paperId: from.id,
        quote: mention.quote,
        page: mention.page,
      ),
      note: '引用 ${target?.shortName ?? ''} · ${target?.title ?? ''}',
      namesPaper: false,
      level: SurfaceLevel.card,
    );
  }
}

class _Similar extends ConsumerWidget {
  const _Similar({
    super.key,
    required this.paper,
    required this.score,
    required this.reason,
  });

  final Paper paper;
  final double score;
  final String reason;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final caption = AppTextStyle.caption1
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    return Block(
      radius: ReadingLayout.cardRadius,
      padding: ReadingLayout.row,
      onPressed: () => showPaper(context, ref, paper.id),
      child: Row(
        spacing: 14,
        children: [
          Expanded(
            child: TextColumn(
              spacing: 3,
              children: [
                Text(
                  paper.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
                Text(
                  '${paper.shortName} · $reason',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: caption,
                ),
              ],
            ),
          ),
          SizedBox(width: 44, child: ShareBar(value: score, height: 4)),
        ],
      ),
    );
  }
}
