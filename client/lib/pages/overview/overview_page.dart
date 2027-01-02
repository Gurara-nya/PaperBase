import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/import_flow.dart';
import '../../app/routes.dart';
import '../../data/app_updater.dart';
import '../../data/importer.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/dash/dash.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_cover.dart';
import '../../widgets/voice_mic_button.dart';
import '../tools/about_page.dart';
import '../tools/nas_sync_page.dart';
import '../tools/remote_agent_page.dart';
import 'reading_cards.dart';

enum _HomeSlot { hero, reading, recent, collections }

List<PopupMenuItem> importMenuItems(BuildContext context, WidgetRef ref) => [
  PopupMenuItem(
    label: '选择文件…',
    subtitle: 'PDF 或 BibTeX',
    glyph: AppGlyphs.importFile,
    onPressed: () => pickAndImport(ref),
  ),
  if (readsFolders)
    PopupMenuItem(
      label: '选择文件夹…',
      subtitle: '连同子文件夹里的 PDF',
      glyph: PaperGlyphs.folder,
      onPressed: () => pickFolderAndImport(ref),
    ),
  PopupMenuItem(
    label: '按 DOI 或 arXiv 编号…',
    glyph: AppGlyphs.link,
    onPressed: () => importIdentifier(context, ref),
  ),
];

/// Focused, calm researcher Home Page laid out on a spring-animated 4-card
/// grid (`MotionFlow`) for zero-jump responsiveness across window sizes and
/// text scales:
/// 1. Hero Ask & Evidence Search Bar (with streaming voice input & rolling stats).
/// 2. Continue Reading Spotlight (`继续阅读`).
/// 3. Recent Literature (`最近收录文献`) & Research Collections (`研究合集`).
class OverviewPage extends ConsumerWidget {
  const OverviewPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tablet = ReadingLayout.hasTabletRail(context);
    // Constrain the whole page on large monitors. On tablets, let the
    // board use the width returned by the folding navigation rail.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: tablet
              ? double.infinity
              : 1080 + 2 * context.listInsets.margin,
        ),
        child: Scaffold(
          title: '概览',
          titleInset: ReadingLayout.pageStart(context),
          iconActions: [
            IconButtonData(
              glyph: AppGlyphs.add,
              tooltip: '添加论文',
              onPressed: null,
              menuItems: () => importMenuItems(context, ref),
            ),
          ],
          body: LayoutBuilder(
            builder: (context, constraints) => DashMetricsScope(
              size: constraints.biggest,
              child: _FocusedHomeBoard(size: constraints.biggest),
            ),
          ),
        ),
      ),
    );
  }
}

class _FocusedHomeBoard extends StatelessWidget {
  const _FocusedHomeBoard({required this.size});

  final Size size;

  static const _cards = <_HomeSlot, Widget>{
    _HomeSlot.hero: _HeroSearchCard(),
    _HomeSlot.reading: ReadingCard(),
    _HomeSlot.recent: _RecentLiteratureCard(),
    _HomeSlot.collections: CollectionsCard(),
  };

  @override
  Widget build(BuildContext context) {
    final metrics = DashMetrics.of(context);
    final phone = dashIsPhone(size.width);
    final columns = dashColumnsOf(size.width);
    final start = ReadingLayout.pageStart(context);
    final end = context.listInsets.margin;
    final padding = EdgeInsets.only(
      top: context.contentTopPadding,
      bottom: context.bottomInset + end,
    );
    return SingleChildScrollView(
      padding: padding,
      child: MotionFlow(
        structure: (phone, columns),
        items: [
          for (final slot in _HomeSlot.values)
            FlowItem(key: slot, child: _cards[slot]!),
        ],
        layout: (width) => _place(
          width,
          start,
          end,
          metrics,
          phone,
          columns,
          size.height - padding.vertical,
        ),
      ),
    );
  }

  static FlowResult _place(
    double width,
    double start,
    double end,
    DashMetrics metrics,
    bool phone,
    int columns,
    double room,
  ) {
    final gap = metrics.gap;
    final rects = <_HomeSlot, Rect>{};
    var top = 0.0;

    void row(double height, List<(_HomeSlot, int)> tiles) {
      final spans = tiles.fold(0, (sum, tile) => sum + tile.$2);
      final unit = (width - start - end - gap * (spans - 1)) / spans;
      var left = start;
      for (final (tile, span) in tiles) {
        final extent = unit * span + gap * (span - 1);
        rects[tile] = Rect.fromLTWH(left, top, extent, height);
        left += extent + gap;
      }
      top += height + gap;
    }

    // Leave two lines for the statistics at phone widths and for NAS status.
    final heroHeight = metrics.pick(132, 140, 136) + 36 * (metrics.scale - 1);
    final listHeight = 330.0 * metrics.scale;

    if (phone || columns < 2) {
      row(heroHeight, const [(_HomeSlot.hero, 1)]);
      row(metrics.middleRow, const [(_HomeSlot.reading, 1)]);
      row(listHeight, const [(_HomeSlot.recent, 1)]);
      row(280 * metrics.scale, const [(_HomeSlot.collections, 1)]);
    } else {
      row(heroHeight, const [(_HomeSlot.hero, 1)]);
      row(metrics.middleRow, const [(_HomeSlot.reading, 1)]);
      row(math.max(290 * metrics.scale, room - top), const [
        (_HomeSlot.recent, 3),
        (_HomeSlot.collections, 2),
      ]);
    }

    return (
      height: top - gap,
      rects: [for (final slot in _HomeSlot.values) rects[slot]!],
    );
  }
}

class _HeroSearchCard extends ConsumerStatefulWidget {
  const _HeroSearchCard();

  @override
  ConsumerState<_HeroSearchCard> createState() => _HeroSearchCardState();
}

class _HeroSearchCardState extends ConsumerState<_HeroSearchCard> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode(debugLabel: 'home-search');

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit() {
    final q = _ctrl.text.trim();
    ref.read(knowledgeTabProvider.notifier).to(KnowledgeTab.search);
    if (q.isNotEmpty) {
      ref.read(askedProvider.notifier).ask(q);
      _ctrl.clear();
    }
    ref.read(navProvider.notifier).to(AppTab.knowledge);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final works = ref.watch(
      libraryProvider.select((state) => state.works.toList()),
    );
    final pdfCount = works.where((p) => p.hasFile).length;
    final itemCount = ref.watch(
      knowledgeProvider.select((state) => state.items.length),
    );
    final claimCount = ref.watch(
      knowledgeProvider.select((state) => state.claims.length),
    );
    final settings = ref.watch(settingsProvider);
    final nasSync = ref.watch(nasSyncProvider);
    final remoteAgent = ref.watch(remoteAgentProvider);
    final update = ref.watch(appUpdaterProvider);
    final metaStyle = DashboardText.label(context);

    return DashboardCard(
      semanticLabel: '知识查证与概览',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: MotionWrap(
                  spacing: ReadingLayout.section,
                  runSpacing: ReadingLayout.tight,
                  children: [
                    GestureDetector(
                      key: const ValueKey('library'),
                      onTap: () => browse(ref, (filter) => filter),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            RollingNumber('${works.length}', style: metaStyle),
                            Text(' 篇文献 · ', style: metaStyle),
                            RollingNumber('$pdfCount', style: metaStyle),
                            Text(' 份全文', style: metaStyle),
                          ],
                        ),
                      ),
                    ),
                    GestureDetector(
                      key: const ValueKey('knowledge'),
                      onTap: () =>
                          ref.read(navProvider.notifier).to(AppTab.knowledge),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            RollingNumber(
                              groupedCount(itemCount),
                              style: metaStyle,
                            ),
                            Text(' 条知识点 · ', style: metaStyle),
                            RollingNumber('$claimCount', style: metaStyle),
                            Text(' 条论断', style: metaStyle),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  GestureDetector(
                    onTap: () =>
                        unawaited(pushPage<void>(context, const AboutPage())),
                    child: SwapText(
                      update.hasUpdate
                          ? '新版本 v${update.latestVersion} ↗'
                          : 'v$kCurrentAppVersion',
                      alignment: AlignmentDirectional.centerEnd,
                      style: update.hasUpdate
                          ? metaStyle.copyWith(color: scheme.primary)
                          : metaStyle,
                    ),
                  ),
                  SpringReveal(
                    visible: settings.nasEnabled,
                    alignment: AlignmentDirectional.topEnd,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: GestureDetector(
                        onTap: () => unawaited(
                          pushPage<void>(
                            context,
                            remoteAgent.hasActiveJobs
                                ? const RemoteAgentPage()
                                : const NasSyncPage(),
                          ),
                        ),
                        child: SwapText(
                          remoteAgent.hasActiveJobs
                              ? 'Codex 解析中 (${remoteAgent.activeJobs.length})'
                              : 'NAS ${nasSync.syncing ? "同步中" : nasSync.route.label}',
                          alignment: AlignmentDirectional.centerEnd,
                          style: remoteAgent.hasActiveJobs
                              ? metaStyle.copyWith(color: scheme.primary)
                              : metaStyle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const Spacer(),
          FieldPlate(
            focusNode: _focus,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: SurfaceLevel.inset.colorOf(scheme),
                shape: AppShape.all(ReadingLayout.cardRadius),
              ),
              child: Padding(
                padding: ReadingLayout.input,
                child: Row(
                  spacing: 8,
                  children: [
                    GlyphIcon(
                      AppGlyphs.search,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        focusNode: _focus,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _submit(),
                        style: AppTextStyle.subheadline.of(context),
                        decoration: const InputDecoration.collapsed(
                          hintText: '提问或查原文',
                        ),
                      ),
                    ),
                    VoiceMicButton(controller: _ctrl),
                    FilledButton(
                      onPressed: _submit,
                      style: const ButtonStyle(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                      ),
                      child: const Text('查证'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecentLiteratureCard extends ConsumerWidget {
  const _RecentLiteratureCard();

  static const _limit = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final papers = ref.watch(
      libraryProvider.select((state) => state.works.toList()),
    )..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final missingPdf = papers.where(PdfFilter.missing.holds).length;

    return DashboardCard(
      padding: DashMetrics.of(context).cardPadding.copyWith(bottom: 0),
      clipBehavior: Clip.antiAlias,
      semanticLabel: '最近收录文献',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(
            glyph: PaperGlyphs.library,
            title: '最近收录文献',
            trailing: [
              TextAction(
                missingPdf > 0 ? '$missingPdf 篇待补 PDF' : '全部文库',
                onPressed: () => browse(
                  ref,
                  (filter) => filter.copyWith(
                    pdf: missingPdf > 0 ? PdfFilter.missing : PdfFilter.any,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: SpringSwap(
              resizes: false,
              lift: 10,
              child: papers.isEmpty
                  ? EmptyNote(
                      key: const ValueKey('empty'),
                      glyph: PaperGlyphs.library,
                      text: readsFolders
                          ? '把 PDF 拖进窗口，或从右上角添加文献'
                          : '从右上角添加你的第一篇文献',
                    )
                  : DashboardFadeOut(
                      key: const ValueKey('list'),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: MotionColumn(
                          gap: 4,
                          children: [
                            for (final p in papers.take(_limit))
                              _RecentRow(key: ValueKey(p.id), paper: p),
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

class _RecentRow extends ConsumerWidget {
  const _RecentRow({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subtitle = [
      if (paper.year case final y?) '$y',
      paper.authorLine,
      if (paper.venue.isNotEmpty) paper.venue,
    ].where((s) => s.isNotEmpty).join(' · ');

    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(ReadingLayout.insetRadius),
      childFills: true,
      onPressed: () => showPaper(context, ref, paper.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          spacing: 12,
          children: [
            SizedBox(
              width: 30,
              height: 40,
              child: PaperCover(paper: paper, radius: 6),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ChangingText(
                    paper.title,
                    maxLines: 2,
                    style: DashboardText.rowTitle(context),
                  ),
                  Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: ChangingText(
                          subtitle,
                          style: DashboardText.label(context),
                        ),
                      ),
                      StatePill(paper: paper),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
