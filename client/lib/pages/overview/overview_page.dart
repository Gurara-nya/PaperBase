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
import 'reading_cards.dart';

enum _HomeSlot {
  hero,
  reading,
  recent,
  collections,
}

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
    return Scaffold(
      title: '概览',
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
    final side = phone ? dashPhoneSideOf(size.width) : 20.0;
    final padding = EdgeInsets.only(
      top: context.contentTopPadding + 4,
      bottom: context.bottomInset + 20,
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
          side,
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
    double side,
    DashMetrics metrics,
    bool phone,
    int columns,
    double room,
  ) {
    final gap = metrics.gap;
    final rects = <_HomeSlot, Rect>{};
    var top = 0.0;

    final maxBoardWidth = 1080.0;
    final effectiveSide = width > maxBoardWidth + side * 2
        ? (width - maxBoardWidth) / 2
        : side;

    void row(double height, List<(_HomeSlot, int)> tiles) {
      final spans = tiles.fold(0, (sum, tile) => sum + tile.$2);
      final unit = (width - effectiveSide * 2 - gap * (spans - 1)) / spans;
      var left = effectiveSide;
      for (final (tile, span) in tiles) {
        final extent = unit * span + gap * (span - 1);
        rects[tile] = Rect.fromLTWH(left, top, extent, height);
        left += extent + gap;
      }
      top += height + gap;
    }

    final heroHeight = metrics.pick(128, 136, 130) * metrics.scale;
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
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          onTap: () =>
                              ref.read(navProvider.notifier).to(AppTab.library),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              RollingNumber('${works.length}', style: metaStyle),
                              Text(' 篇文献（', style: metaStyle),
                              RollingNumber('$pdfCount', style: metaStyle),
                              Text(' 份全文）', style: metaStyle),
                            ],
                          ),
                        ),
                        Text('  ·  ', style: metaStyle),
                        GestureDetector(
                          onTap: () => ref
                              .read(navProvider.notifier)
                              .to(AppTab.knowledge),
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
                        if (settings.nasEnabled) ...[
                          Text('  ·  ', style: metaStyle),
                          GestureDetector(
                            onTap: () => unawaited(
                              pushPage<void>(context, const NasSyncPage()),
                            ),
                            child: SwapText(
                              'NAS ${nasSync.syncing ? "同步中" : nasSync.route.label}',
                              style: metaStyle,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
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
            ],
          ),
          const Spacer(),
          FieldPlate(
            focusNode: _focus,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: SurfaceLevel.inset.colorOf(scheme),
                shape: AppShape.all(16),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                child: Row(
                  spacing: 8,
                  children: [
                    GlyphIcon(
                      AppGlyphs.search,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: {
                          const SingleActivator(LogicalKeyboardKey.enter):
                              _submit,
                        },
                        child: TextField(
                          controller: _ctrl,
                          focusNode: _focus,
                          style: AppTextStyle.subheadline.of(context),
                          decoration: const InputDecoration.collapsed(
                            hintText: '提问或检索跨文献原文证据（支持右侧语音输入）…',
                          ),
                        ),
                      ),
                    ),
                    VoiceMicButton(controller: _ctrl),
                    FilledButton(
                      onPressed: _submit,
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
    final missingPdf = papers
        .where((p) => !p.demo && p.state == IndexState.noFile)
        .length;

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
              if (missingPdf > 0)
                TextAction(
                  '$missingPdf 篇待补 PDF',
                  onPressed: () => browse(
                    ref,
                    (f) => f.copyWith(view: SmartView.care),
                  ),
                )
              else
                TextAction(
                  '全部文库',
                  onPressed: () =>
                      ref.read(navProvider.notifier).to(AppTab.library),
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
                          gap: 2,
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
      paper.authorLine,
      if (paper.year case final y?) '$y',
      if (paper.venue.isNotEmpty) paper.venue,
    ].where((s) => s.isNotEmpty).join(' · ');

    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(14),
      childFills: true,
      onPressed: () => showPaper(context, ref, paper.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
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
                    style: DashboardText.rowTitle(context),
                  ),
                  ChangingText(
                    subtitle,
                    style: DashboardText.label(context),
                  ),
                ],
              ),
            ),
            StatePill(paper: paper),
          ],
        ),
      ),
    );
  }
}
