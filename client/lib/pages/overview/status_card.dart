import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/import_flow.dart';
import '../../app/messages.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/dash/dash.dart';
import '../../ui/ui.dart';
import '../../widgets/bars.dart';

/// How much there is and what is being done about the rest.
class StatusCard extends ConsumerWidget {
  const StatusCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = DashMetrics.of(context);
    final colorScheme = context.colorScheme;
    final works = ref.watch(
      libraryProvider.select((state) => state.works.toList()),
    );
    final queue = ref.watch(queueProvider);
    final backend = ref.watch(backendProvider);
    final waitsBackend = backend.missing.contains(BackendPart.indexing);
    final waiting = ref.watch(waitingPapersProvider);
    final able = waiting.where(backend.canIndex).length;
    final items = ref.watch(
      knowledgeProvider.select((state) => state.items.length),
    );
    final importing = ref.watch(importProgressProvider);
    final ready = works
        .where((paper) => paper.state == IndexState.ready)
        .length;
    final current = queue.current == null
        ? null
        : ref.watch(paperProvider(queue.current!));
    final empty = works.isEmpty;
    final working = current != null;
    final (chip, tone) = switch (null) {
      _ when importing != null => ('正在导入', DashboardChipTone.ok),
      _ when working && queue.running => ('处理中', DashboardChipTone.ok),
      _ when working => ('已暂停', DashboardChipTone.warn),
      _ when able > 0 => ('$able 篇排队', DashboardChipTone.idle),
      _ => ('就绪', DashboardChipTone.idle),
    };
    final line = switch (null) {
      _ when importing != null => '正在导入 ${importing.$1} / ${importing.$2}',
      _ when empty => readsFolders ? '把 PDF 拖进窗口，或从右上角添加' : '从右上角添加论文',
      _ when current != null =>
        '${queue.progress?.state.label ?? '准备中'} · ${current.shortName}',
      _ when able > 0 => '$able 篇等待整理，按右侧按钮开始',
      _ when waiting.isNotEmpty && waitsBackend =>
        '${waiting.length} 篇等待后端接入后索引',
      _ when waiting.isNotEmpty =>
        '${waiting.length} 篇等待在“工具 → 模型与题录”配置模型后整理',
      _ => '所有论文都已整理',
    };
    final share = importing != null
        ? importing.$1 / importing.$2
        : working
        ? queue.share
        : 0.0;
    final button = metrics.pick(84, 104, 88);
    final slot = metrics.pick(100, 120, 96);
    final end = metrics.pick(20, 22, 16);
    final figure = metrics.style(
      context,
      (style) => DashboardText.figure(context, style),
      AppTextStyle.title1,
      AppTextStyle.largeTitle,
      AppTextStyle.largeTitle,
    );
    return DashboardCard(
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      semanticLabel: '论文库状态',
      child: Stack(
        fit: StackFit.expand,
        children: [
          CookieBackdrop(
            running: queue.running && working,
            size: metrics.pick(250, 290, 240),
            end: metrics.pick(-64, -64, -60),
            top: metrics.pick(-75, -87, -66),
          ),
          Padding(
            padding: metrics.cardPadding.add(
              EdgeInsetsDirectional.only(end: slot),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DashboardCardHeader(
                  glyph: PaperGlyphs.library,
                  title: '论文库',
                  leading: [
                    SpringSwap(
                      axis: Axis.horizontal,
                      child: DashboardChip(
                        key: ValueKey(chip),
                        label: chip,
                        tone: tone,
                        dot: true,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  spacing: 6,
                  children: [
                    RollingNumber(groupedCount(works.length), style: figure),
                    Text('篇', style: DashboardText.unit(context)),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    RollingNumber(
                      '$ready',
                      style: DashboardText.label(context),
                    ),
                    Text(' 篇已入知识库 · ', style: DashboardText.label(context)),
                    RollingNumber(
                      groupedCount(items),
                      style: DashboardText.label(context),
                    ),
                    Text(' 条知识', style: DashboardText.label(context)),
                  ],
                ),
                const Spacer(),
                RollingText(
                  line,
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .toTabular
                      .copyWith(color: colorScheme.onSurface),
                ),
                SpringReveal(
                  visible: working || importing != null,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: ShareBar(value: share),
                  ),
                ),
              ],
            ),
          ),
          PositionedDirectional(
            end: end,
            top: 0,
            bottom: 0,
            width: button,
            child: Center(
              child: PowerToggle(
                size: button,
                running: queue.running && working,
                tooltip: queue.running && working ? '暂停整理' : '开始整理',
                onPressed: () {
                  if (!working && able == 0) {
                    showMessage(
                      waiting.isEmpty
                          ? '没有等待整理的论文'
                          : waitsBackend
                          ? '你导入的论文要等后端接入后才能索引'
                          : '请先到“工具 → 模型与题录”配置大模型',
                    );
                    return;
                  }
                  if (working) {
                    ref.read(queueProvider.notifier).toggle();
                  } else {
                    ref.read(queueProvider.notifier).start();
                  }
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A thin bar on a spring.
class ShareBar extends StatelessWidget {
  const ShareBar({super.key, required this.value, this.height = 5});

  final double value;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.inset.colorOf(colorScheme),
        shape: AppShape.full,
      ),
      child: SpringBuilder(
        value: value,
        spring: Springs.size,
        builder: (context, value, _) => FractionallySizedBox(
          widthFactor: value.clamp(0.0, 1.0),
          alignment: AlignmentDirectional.centerStart,
          child: Container(
            height: height,
            decoration: ShapeDecoration(
              color: colorScheme.primary,
              shape: AppShape.full,
            ),
          ),
        ),
      ),
    );
  }
}

class _FigureCard extends StatelessWidget {
  const _FigureCard({
    required this.glyph,
    required this.title,
    required this.unit,
    required this.values,
    required this.note,
    required this.onTap,
  });

  final Glyph glyph;
  final String title;
  final String unit;
  final List<int> values;
  final String note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final metrics = DashMetrics.of(context);
    final total = values.fold(0, (sum, value) => sum + value);
    return DashboardCard(
      onTap: onTap,
      semanticLabel: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DashboardCardHeader(glyph: glyph, title: title, chevron: true),
          SizedBox(height: metrics.pick(4, 10, 6)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            spacing: 5,
            children: [
              RollingNumber(
                compactCount(total),
                style: metrics.style(
                  context,
                  (style) => DashboardText.figure(context, style),
                  AppTextStyle.title2,
                  AppTextStyle.title1,
                  AppTextStyle.title2,
                ),
              ),
              Text(unit, style: DashboardText.unit(context)),
              const Spacer(),
              Text(note, style: DashboardText.label(context)),
            ],
          ),
          SizedBox(height: metrics.pick(8, 14, 10)),
          Expanded(
            child: DailyBars(values: values, unit: unit),
          ),
        ],
      ),
    );
  }
}

class AddedCard extends ConsumerWidget {
  const AddedCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => _FigureCard(
    glyph: AppGlyphs.importFile,
    title: '入库',
    unit: '篇',
    note: '近 14 天',
    values: ref.watch(dailyAddedProvider),
    onTap: () {
      ref
          .read(settingsProvider.notifier)
          .change(
            (state) =>
                state.copyWith(sort: LibrarySort.added, sortAscending: false),
          );
      ref.read(navProvider.notifier).to(AppTab.library);
    },
  );
}

class QueriesCard extends ConsumerWidget {
  const QueriesCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => _FigureCard(
    glyph: PaperGlyphs.robot,
    title: 'Agent 查询',
    unit: '次',
    note: '近 14 天',
    values: ref.watch(dailyCallsProvider),
    onTap: () => ref.read(navProvider.notifier).to(AppTab.tools),
  );
}

/// How the library is searched, for the knowledge page and for agents alike.
class SearchModeCard extends ConsumerWidget {
  const SearchModeCard({super.key});

  static const _inset = 8.0;

  static Glyph _glyphOf(SearchMode mode) => switch (mode) {
    SearchMode.hybrid => AppGlyphs.layers,
    SearchMode.semantic => AppGlyphs.sparkle,
    SearchMode.keyword => AppGlyphs.matchCase,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = DashMetrics.of(context);
    final mode = ref.watch(
      settingsProvider.select((state) => state.searchMode),
    );
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    return DashboardCard(
      padding: const EdgeInsets.all(_inset),
      semanticLabel: '检索模式',
      child: ConnectedButtonGroup(
        children: [
          for (final (index, item) in SearchMode.values.indexed)
            Expanded(
              child: ConnectedButton(
                selected: item == mode,
                first: index == 0,
                last: index == SearchMode.values.length - 1,
                outer: metrics.cardRadius - _inset,
                inner: 12,
                background: DashboardColors.of(context).tone,
                semanticLabel: '${item.label}检索',
                onTap: () => ref
                    .read(settingsProvider.notifier)
                    .change((state) => state.copyWith(searchMode: item)),
                builder: (foreground) => SizedBox.expand(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 7,
                    children: [
                      GlyphIcon(_glyphOf(item), size: 18, color: foreground),
                      Flexible(
                        child: Text(
                          '${item.label}检索',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style.copyWith(color: foreground),
                        ),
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

class _SwitchCard extends StatelessWidget {
  const _SwitchCard({
    required this.glyph,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Glyph glyph;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final metrics = DashMetrics.of(context);
    return DashboardCard(
      padding: EdgeInsets.zero,
      child: DashboardSwitchRow(
        glyph: glyph,
        title: title,
        subtitle: subtitle,
        value: value,
        onChanged: onChanged,
        iconSize: metrics.pick(36, 40, 40),
        radius: metrics.cardRadius,
        color: Colors.transparent,
        padding: EdgeInsets.symmetric(horizontal: metrics.pick(12, 14, 14)),
        onTap: () => onChanged(!value),
      ),
    );
  }
}

class AutoIndexCard extends ConsumerWidget {
  const AutoIndexCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (on, hasModel) = ref.watch(
      settingsProvider.select((state) => (state.autoIndex, state.hasModel)),
    );
    final waits = ref
        .watch(backendProvider)
        .missing
        .contains(BackendPart.indexing);
    return _SwitchCard(
      glyph: AppGlyphs.sync,
      title: '自动整理',
      subtitle: switch (on) {
        _ when waits => '等后端接入',
        true when !hasModel => '待配置模型',
        true => '导入后立即处理',
        false => '手动开始',
      },
      value: on,
      onChanged: (value) => ref
          .read(settingsProvider.notifier)
          .change((state) => state.copyWith(autoIndex: value)),
    );
  }
}

class AgentAccessCard extends ConsumerWidget {
  const AgentAccessCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (on, port) = ref.watch(
      settingsProvider.select((state) => (state.agentAccess, state.agentPort)),
    );
    final waits = ref
        .watch(backendProvider)
        .missing
        .contains(BackendPart.service);
    return _SwitchCard(
      glyph: PaperGlyphs.robot,
      title: 'Agent 接入',
      subtitle: switch (on) {
        _ when waits => '等后端接入',
        true => '127.0.0.1:$port',
        false => '已关闭',
      },
      value: on,
      onChanged: (value) => ref
          .read(settingsProvider.notifier)
          .change((state) => state.copyWith(agentAccess: value)),
    );
  }
}
