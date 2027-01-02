import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/routes.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/dash/card.dart' show DashboardFadeOut;
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/passages.dart';
import '../../widgets/plate.dart';
import '../notes/memo_actions.dart';
import '../notes/source_picker.dart';
import '../paper/paper_notes.dart';

void openComparison(BuildContext context, Iterable<String> ids) =>
    unawaited(pushPage<void>(context, ComparePage(ids: ids.toSet().toList())));

enum _Lens {
  overview('概要'),
  marks('批注'),
  method('方法', KnowledgeKind.method),
  data('数据', KnowledgeKind.data),
  results('结果', KnowledgeKind.result);

  const _Lens(this.label, [this.kind]);
  final String label;
  final KnowledgeKind? kind;
}

/// A temporary reading set. Removing a column changes neither its star nor
/// library membership. Only explicit folder and note actions persist the set.
class ComparePage extends ConsumerStatefulWidget {
  const ComparePage({super.key, required this.ids});
  final List<String> ids;
  @override
  ConsumerState<ComparePage> createState() => _ComparePageState();
}

class _ComparePageState extends ConsumerState<ComparePage> {
  late final _ids = widget.ids.toSet();
  var _lens = _Lens.overview;

  Future<void> _add() async {
    final s = await chooseSource(context, excludePapers: _ids);
    if (s != null && mounted) setState(() => _ids.add(s.paperId));
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(libraryProvider.select((s) => s.papers));
    final papers = [for (final id in _ids) ?all[id]];
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final side = context.listInsets.margin;
    final lens = _lens;
    return Scaffold(
      title: '文献对比',
      primaryAction: IconButtonData(
        glyph: AppGlyphs.add,
        tooltip: '添加对比文献',
        onPressed: () => unawaited(_add()),
      ),
      body: Builder(
        builder: (context) => FloatingStrip(
          height: 106 + (scale - 1) * 20,
          strip: Padding(
            padding: EdgeInsets.symmetric(horizontal: side),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 540),
                  child: SegmentedControl<_Lens>(
                    track: const Plate(
                      radius: null,
                      padding: EdgeInsets.zero,
                      child: SizedBox.expand(),
                    ),
                    segments: [
                      for (final option in _Lens.values) (option, option.label),
                    ],
                    value: lens,
                    onChanged: (value) => setState(() => _lens = value),
                  ),
                ),
                Expanded(
                  child: Row(
                    spacing: 4,
                    children: [
                      RollingText(
                        '共 ${papers.length} 篇',
                        style: AppTextStyle.footnote.of(context).toTabular,
                      ),
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                TextAction(
                                  '存为合集',
                                  onPressed: papers.isEmpty
                                      ? null
                                      : () => unawaited(
                                          newCollection(
                                            context,
                                            ref,
                                            papers: [
                                              for (final p in papers) p.id,
                                            ],
                                          ),
                                        ),
                                ),
                                TextAction(
                                  '写对比笔记',
                                  onPressed: papers.isEmpty
                                      ? null
                                      : () => newMemo(
                                          context,
                                          ref,
                                          sources: [
                                            for (final p in papers)
                                              MemoSource.paper(p),
                                          ],
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          body: Builder(
            builder: (context) => LayoutBuilder(
              builder: (context, box) {
                final padding = EdgeInsets.fromLTRB(
                  side,
                  context.contentTopPadding + 2,
                  side,
                  context.bottomInset + 24,
                );
                final room = box.maxHeight - padding.vertical;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    MotionGrid<Paper>(
                      items: papers,
                      keyOf: (p) => p.id,
                      revision: lens,
                      specOf: (width) {
                        final columns = math.min(
                          math.max(1, papers.length),
                          ((width - padding.horizontal + 12) /
                                  (296 + 52 * (scale - 1)))
                              .floor()
                              .clamp(1, 4),
                        );
                        return GridSpec(
                          columns: columns,
                          gap: 12,
                          rowGap: 12,
                          padding: padding,
                          itemHeight: math.max(
                            300 * scale,
                            columns == 1 && papers.length > 1
                                ? room * 0.59
                                : room,
                          ),
                        );
                      },
                      builder: (context, p, i) => _Column(
                        paper: p,
                        number: i + 1,
                        lens: lens,
                        remove: () => setState(() => _ids.remove(p.id)),
                      ),
                    ),
                    SpringFade(
                      visible: papers.isEmpty,
                      child: const EmptyState(
                        glyph: PaperGlyphs.balance,
                        title: '还没有对比文献',
                        detail: '用右上角的加号选取文献',
                        clearsBar: true,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Column extends ConsumerWidget {
  const _Column({
    required this.paper,
    required this.number,
    required this.lens,
    required this.remove,
  });
  final Paper paper;
  final int number;
  final _Lens lens;
  final VoidCallback remove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final scheme = context.colorScheme;
    final meta = AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    final marks = ref.watch(highlightsProvider(paper.id));
    final p = paper;
    final linked = ref.watch(linkedMemosProvider(p.id));
    final items = lens.kind == null
        ? const <KnowledgeItem>[]
        : ref
              .watch(knowledgeProvider)
              .items
              .where(
                (item) =>
                    item.passage.paperId == p.id && item.kind == lens.kind,
              )
              .toList();
    final overview = [
      if (p.note.trim().isNotEmpty) ('我的笔记', p.note),
      if (p.summary.trim().isNotEmpty) ('核心概括', p.summary),
      if (p.abstract.trim().isNotEmpty) ('摘要', p.abstract),
      if (p.tags.isNotEmpty) ('标签', p.tags.join(' · ')),
    ];
    return Block(
      padding: ReadingLayout.row,
      radius: ReadingLayout.cardRadius,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 42,
            child: Row(
              children: [
                Expanded(
                  child: RollingText(
                    '${number.toString().padLeft(2, "0")}  ·  ${p.year ?? "年份未知"}',
                    style: meta.toTabular,
                  ),
                ),
                IconButton(
                  tooltip: p.starred ? '取消星标' : '加星标',
                  onPressed: () => ref
                      .read(libraryProvider.notifier)
                      .editPaper(
                        p.id,
                        (current) =>
                            current.copyWith(starred: !current.starred),
                      ),
                  icon: StarGlyph(starred: p.starred, size: 17),
                ),
                IconButton(
                  tooltip: '移出对比',
                  onPressed: remove,
                  icon: const GlyphIcon(AppGlyphs.close, size: 17),
                ),
              ],
            ),
          ),
          PressSurface(
            onPressed: () => showPaper(context, ref, p.id),
            fill: Colors.transparent,
            shape: AppShape.all(10),
            child: SizedBox(
              height: 44 * scale,
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: ChangingText(
                  p.title,
                  maxLines: 2,
                  style: AppTextStyle.headline.of(context, emphasized: true),
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          ChangingText(
            [p.authorLine, if (p.venue.isNotEmpty) p.venue].join(' · '),
            style: meta,
          ),
          const SizedBox(height: 10),
          Container(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
          Expanded(
            child: SpringSwap(
              resizes: false,
              lift: 8,
              child: DashboardFadeOut(
                key: ValueKey(lens),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 12, bottom: 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      if (lens == _Lens.overview) ...[
                        for (final (heading, text) in overview)
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 6,
                            children: [
                              Text(
                                heading,
                                style: AppTextStyle.footnote
                                    .of(context, emphasized: true)
                                    .copyWith(color: scheme.primary),
                              ),
                              FoldText(
                                text,
                                lines: 7,
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(height: 1.5),
                              ),
                            ],
                          ),
                        for (final memo in linked)
                          Block(
                            onPressed: () => openMemo(context, memo),
                            color: SurfaceLevel.block.colorOf(scheme),
                            child: ChangingText(
                              '随记 · ${memo.displayTitle}',
                              maxLines: 2,
                            ),
                          ),
                        if (overview.isEmpty && linked.isEmpty)
                          Text('暂无笔记或摘要，可以打开详情补充。', style: meta),
                      ] else if (lens == _Lens.marks) ...[
                        for (final h in marks)
                          HighlightTile(key: ValueKey(h.id), highlight: h),
                        if (marks.isEmpty) Text('还没有划线或批注', style: meta),
                      ] else ...[
                        for (final item in items)
                          PassageTile(
                            key: ValueKey(item.id),
                            passage: item.passage,
                            note: item.text,
                            namesPaper: false,
                            glyph: kindGlyphOf(item.kind),
                          ),
                        if (items.isEmpty)
                          Text('尚未收录这篇文献的${lens.label}原句', style: meta),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextAction(
                    '查看详情',
                    onPressed: () => showPaper(context, ref, p.id),
                  ),
                ),
              ),
              if (p.hasFile)
                TonalButton(
                  label: '阅读',
                  glyph: PaperGlyphs.openBook,
                  onPressed: () => readPaper(context, ref, p.id),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
