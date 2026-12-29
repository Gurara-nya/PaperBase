import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/paper_cover.dart';
import '../../widgets/remote_analyze_sheet.dart';
import '../../widgets/split_pane.dart';
import 'paper_info.dart';
import 'paper_knowledge.dart';
import 'paper_notes.dart';

enum PaperTab {
  info('概要'),
  knowledge('知识'),
  notes('笔记'),
  relations('关联');

  const PaperTab(this.label);

  final String label;
}

/// A paper on a page of its own.
class PaperPage extends ConsumerStatefulWidget {
  const PaperPage({
    super.key,
    required this.paperId,
    this.initialTab = PaperTab.info,
  });

  final String paperId;
  final PaperTab initialTab;

  @override
  ConsumerState<PaperPage> createState() => _PaperPageState();
}

class _PaperPageState extends ConsumerState<PaperPage> {
  /// Another one once the paper was merged into it.
  late var _id = widget.paperId;

  @override
  Widget build(BuildContext context) {
    final paper = ref.watch(paperProvider(_id));
    return Scaffold(
      title: '论文',
      iconActions: [
        if (paper != null) ...[
          IconButtonData(
            glyph: AppGlyphs.star,
            tooltip: paper.starred ? '取消星标' : '加星标',
            isSelected: paper.starred,
            onPressed: () => ref
                .read(libraryProvider.notifier)
                .editPaper(
                  paper.id,
                  (own) => own.copyWith(starred: !own.starred),
                ),
          ),
          IconButtonData(
            glyph: AppGlyphs.more,
            tooltip: '更多',
            onPressed: null,
            menuItems: () =>
                paperMenuItems(context, ref, [paper], showsDetail: false),
          ),
        ],
      ],
      body: Builder(
        builder: (context) => StateSwap(
          state: paper?.id ?? '',
          child: paper == null
              ? const EmptyState(
                  glyph: PaperGlyphs.library,
                  title: '这篇论文已移出论文库',
                )
              : PageScroll(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    context.contentTopPadding + 4,
                    20,
                    context.bottomInset + 32,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: _Detail(
                        paper: paper,
                        initialTab: widget.initialTab,
                        onMerged: (id) => setState(() => _id = id),
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// The same beside a list or the graph.
class PaperPane extends ConsumerStatefulWidget {
  const PaperPane({super.key, required this.paperId, required this.onClose});

  final String paperId;
  final VoidCallback onClose;

  @override
  ConsumerState<PaperPane> createState() => _PaperPaneState();
}

class _PaperPaneState extends ConsumerState<PaperPane> {
  Paper? _last;

  @override
  Widget build(BuildContext context) {
    // Removed, a paper stays to be seen while its pane leaves.
    final paper = _last = ref.watch(paperProvider(widget.paperId)) ?? _last;
    if (paper == null) {
      return const SizedBox.expand();
    }
    return PaneFrame(
      contentKey: paper.id,
      onClose: widget.onClose,
      actions: [
        IconButton(
          tooltip: paper.starred ? '取消星标' : '加星标',
          onPressed: () => ref
              .read(libraryProvider.notifier)
              .editPaper(
                paper.id,
                (own) => own.copyWith(starred: !own.starred),
              ),
          icon: StarGlyph(starred: paper.starred),
        ),
        PopupAnchor(
          popupBuilder: (_) => PopupMenu(
            items: paperMenuItems(context, ref, [paper]),
            maxVisibleItems: 12,
          ),
          targetBuilder: (open) => IconButton(
            tooltip: '更多',
            onPressed: open,
            icon: const GlyphIcon(AppGlyphs.more, size: 20),
          ),
        ),
      ],
      child: _Detail(paper: paper),
    );
  }
}

class _Detail extends ConsumerStatefulWidget {
  const _Detail({
    required this.paper,
    this.onMerged,
    this.initialTab = PaperTab.info,
  });

  final Paper paper;
  final ValueChanged<String>? onMerged;
  final PaperTab initialTab;

  @override
  ConsumerState<_Detail> createState() => _DetailState();
}

class _DetailState extends ConsumerState<_Detail> {
  late var _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final paper = widget.paper;
    final colorScheme = context.colorScheme;
    final items = ref.watch(
      knowledgeProvider.select(
        (state) => state.items
            .where((item) => item.passage.paperId == paper.id)
            .length,
      ),
    );
    final marks = ref.watch(highlightsProvider(paper.id)).length;
    final activeRemoteJob = ref.watch(
      remoteAgentProvider.select((s) => s.activeJobForPaper(paper.id)),
    );
    final canRemoteAnalyze =
        !paper.demo && paper.kind != PaperKind.manuscript;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 16,
          children: [
            SizedBox(width: 96, height: 128, child: PaperCover(paper: paper)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 5,
                children: [
                  SpringSwap(
                    child: SelectableText(
                      paper.title,
                      key: ValueKey(paper.title),
                      style: AppTextStyle.headline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                  ),
                  SpringSwap(
                    child: Text(
                      [
                        paper.authorLine,
                        paper.sourceLine,
                      ].where((line) => line.isNotEmpty).join('\n'),
                      key: ValueKey((paper.authorLine, paper.sourceLine)),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: colorScheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    spacing: 8,
                    children: [
                      StatePill(paper: paper),
                      Flexible(
                        child: SwapText(
                          [
                            if (items > 0) '$items 条知识',
                            if (marks > 0) '$marks 条批注',
                          ].join(' · '),
                          style: AppTextStyle.caption1
                              .of(context)
                              .toTabular
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          spacing: 10,
          children: [
            Expanded(
              child: FilledButton.icon(
                style: const ButtonStyle(minimumSize: Size(0, 44)),
                onPressed: paper.hasFile
                    ? () => readPaper(context, ref, paper.id)
                    : null,
                icon: const GlyphIcon(PaperGlyphs.openBook, size: 18),
                label: SwapText(
                  paper.reading == ReadState.reading && paper.progress > 0
                      ? '继续读 · 第 ${paper.lastPage} 页'
                      : '阅读',
                  alignment: Alignment.center,
                ),
              ),
            ),
            TonalButton(
              size: TonalButtonSize.bar,
              glyph: PaperGlyphs.quote,
              label: '引用',
              onPressed: () => copyCitations(ref, [
                paper,
              ], ref.read(settingsProvider).citationStyle),
            ),
            if (canRemoteAnalyze)
              TonalButton(
                size: TonalButtonSize.bar,
                glyph: PaperGlyphs.robot,
                label: activeRemoteJob != null
                    ? '解析中'
                    : (context.isMobileView ? '解析' : 'Agent 解析'),
                onPressed: activeRemoteJob != null
                    ? () => showRemoteJobDetailSheet(
                        context,
                        ref,
                        activeRemoteJob.id,
                      )
                    : () => showRemoteAnalyzeSheet(context, ref, [paper]),
              ),
          ],
        ),
        if (activeRemoteJob != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: RemoteJobCard(
              job: activeRemoteJob,
              compact: true,
              onTap: () =>
                  showRemoteJobDetailSheet(context, ref, activeRemoteJob.id),
            ),
          ),
        SpringReveal(
          visible: paper.reading == ReadState.reading,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
            child: WaveProgress(value: paper.progress),
          ),
        ),
        const SizedBox(height: 18),
        SegmentedControl<PaperTab>(
          segments: [for (final tab in PaperTab.values) (tab, tab.label)],
          value: _tab,
          onChanged: (tab) => setState(() => _tab = tab),
        ),
        const SizedBox(height: 16),
        SpringSwap(
          lift: 10,
          child: KeyedSubtree(
            key: ValueKey(_tab),
            child: switch (_tab) {
              PaperTab.info => PaperInfo(
                paper: paper,
                onMerged: widget.onMerged,
              ),
              PaperTab.knowledge => PaperKnowledge(paper: paper),
              PaperTab.notes => PaperNotes(paper: paper),
              PaperTab.relations => PaperRelations(paper: paper),
            },
          ),
        ),
      ],
    );
  }
}
