import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/dash/dash.dart';
import '../../ui/ui.dart';
import '../../widgets/bars.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_cover.dart';

/// The paper left open last.
final resumableProvider = Provider<Paper?>((ref) {
  final papers =
      [
        ...ref
            .watch(libraryProvider)
            .works
            .where(
              (paper) => paper.hasFile && paper.reading == ReadState.reading,
            ),
      ]..sort(
        (a, b) => (b.openedAt ?? b.addedAt).compareTo(a.openedAt ?? a.addedAt),
      );
  return papers.firstOrNull;
});

class ReadingCard extends ConsumerWidget {
  const ReadingCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = DashMetrics.of(context);
    final paper = ref.watch(resumableProvider);
    return DashboardCard(
      onTap: paper == null ? null : () => readPaper(context, ref, paper.id),
      semanticLabel: '继续阅读',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: PaperGlyphs.openBook,
            title: '继续阅读',
            trailing: [
              SpringSwap(
                alignment: AlignmentDirectional.centerEnd,
                child: paper == null
                    ? const SizedBox(key: ValueKey('none'), height: 18)
                    : Row(
                        key: const ValueKey('open'),
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          if (paper.openedAt case final time?)
                            SwapText(
                              relativeTime(time),
                              alignment: AlignmentDirectional.centerEnd,
                              style: DashboardText.label(context),
                            ),
                          GlyphIcon(
                            AppGlyphs.chevronForward,
                            size: 18,
                            color: context.colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
              ),
            ],
          ),
          SizedBox(height: metrics.pick(10, 14, 12)),
          Expanded(
            child: SpringSwap(
              resizes: false,
              child: paper == null
                  ? const EmptyNote(
                      key: ValueKey('none'),
                      glyph: PaperGlyphs.openBook,
                      text: '打开一篇论文，读到哪里都会记在这里',
                    )
                  : _Resume(key: ValueKey(paper.id), paper: paper),
            ),
          ),
        ],
      ),
    );
  }
}

class _Resume extends StatelessWidget {
  const _Resume({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        AspectRatio(
          aspectRatio: 0.74,
          child: PaperCover(paper: paper, radius: 10),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ChangingText(
                paper.title,
                maxLines: 2,
                style: AppTextStyle.subheadline.of(context, emphasized: true),
              ),
              const SizedBox(height: 2),
              ChangingText(
                paper.authorLine,
                style: DashboardText.label(context),
              ),
              const Spacer(),
              Row(
                spacing: 12,
                children: [
                  Expanded(child: WaveProgress(value: paper.progress)),
                  SwapText(
                    '第 ${paper.lastPage} / ${paper.pages} 页',
                    alignment: AlignmentDirectional.centerEnd,
                    style: DashboardText.label(context),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What needs a hand, each line leading to the papers it counts.
class CareCard extends ConsumerWidget {
  const CareCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final works = ref.watch(
      libraryProvider.select((state) => state.works.toList()),
    );
    int count(bool Function(Paper paper) test) => works.where(test).length;
    final rows = [
      (
        AppGlyphs.warning,
        '解析失败',
        count((paper) => paper.state == IndexState.failed),
      ),
      (
        AppGlyphs.importFile,
        '缺少原文',
        count((paper) => paper.state == IndexState.noFile),
      ),
      (AppGlyphs.copy, '疑似重复', count((paper) => paper.duplicateOf.isNotEmpty)),
      (
        AppGlyphs.edit,
        '题录不全',
        count((paper) => paper.lacksMetadata && !paper.demo),
      ),
    ];
    final total = rows.fold(0, (sum, row) => sum + row.$3);
    final colorScheme = context.colorScheme;
    return DashboardCard(
      onTap: () =>
          browse(ref, (filter) => filter.copyWith(view: SmartView.care)),
      semanticLabel: '待处理',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: AppGlyphs.wrench,
            title: '待处理',
            chevron: true,
            trailing: [
              RollingNumber('$total', style: DashboardText.label(context)),
            ],
          ),
          const SizedBox(height: 6),
          for (final (glyph, label, value) in rows)
            Expanded(
              child: FittedRow(
                child: Row(
                  spacing: 9,
                  children: [
                    GlyphIcon(
                      glyph,
                      size: 16,
                      color: value > 0
                          ? colorScheme.warning
                          : colorScheme.onSurfaceVariant.opacity60,
                    ),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(
                              color: value > 0
                                  ? colorScheme.onSurface
                                  : colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                    RollingNumber(
                      '$value',
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .toTabular,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What the knowledge base is made of.
class MakeupCard extends ConsumerWidget {
  const MakeupCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(knowledgeProvider.select((state) => state.items));
    return DashboardCard(
      onTap: () => ref.read(navProvider.notifier).to(AppTab.knowledge),
      semanticLabel: '知识构成',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: PaperGlyphs.lightbulb,
            title: '知识构成',
            chevron: true,
            trailing: [
              RollingNumber(
                '${items.length}',
                style: DashboardText.label(context),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: NamedBars(
              rows: [
                for (final kind in KnowledgeKind.values)
                  (
                    name: kind.label,
                    value: items.where((item) => item.kind == kind).length,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CollectionsCard extends ConsumerWidget {
  const CollectionsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final works = library.works.toList();
    return DashboardCard(
      padding: DashMetrics.of(context).cardPadding.copyWith(bottom: 0),
      clipBehavior: Clip.antiAlias,
      semanticLabel: '合集',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DashboardCardHeader(glyph: PaperGlyphs.folder, title: '合集'),
          const SizedBox(height: 10),
          Expanded(
            child: SpringSwap(
              resizes: false,
              child: library.collections.isEmpty
                  ? const EmptyNote(
                      key: ValueKey('none'),
                      glyph: PaperGlyphs.folder,
                      text: '在文库里把论文分进合集，Agent 也能按合集取证',
                    )
                  : DashboardFadeOut(
                      key: const ValueKey('some'),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: MotionColumn(
                          gap: 4,
                          children: [
                            for (final entry in library.collections)
                              _CollectionRow(
                                key: ValueKey(entry.id),
                                collection: entry,
                                count: works
                                    .where(
                                      (paper) =>
                                          paper.collections.contains(entry.id),
                                    )
                                    .length,
                                total: works.length,
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectionRow extends ConsumerWidget {
  const _CollectionRow({
    super.key,
    required this.collection,
    required this.count,
    required this.total,
  });

  final Collection collection;
  final int count;
  final int total;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DashboardBlock(
      radius: ReadingLayout.insetRadius,
      padding: EdgeInsets.symmetric(
        horizontal: ReadingLayout.gap,
        vertical:
            6 + Pill.height * MediaQuery.textScalerOf(context).scale(1) / 2,
      ),
      onTap: () => browse(
        ref,
        (filter) => filter.copyWith(collection: () => collection.id),
      ),
      semanticLabel: collection.name,
      child: Row(
        spacing: 10,
        children: [
          CollectionDot(color: collection.color),
          Expanded(
            child: ChangingText(
              collection.name,
              style: DashboardText.rowTitle(context),
            ),
          ),
          RollingNumber('$count', style: DashboardText.label(context)),
        ],
      ),
    );
  }
}
