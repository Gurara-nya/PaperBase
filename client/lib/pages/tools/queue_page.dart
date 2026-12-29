import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/routes.dart';
import '../../data/agent_workspace.dart';
import '../../data/backend.dart';
import '../../data/importer.dart';
import '../../data/local_backend.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_cover.dart';
import '../../widgets/remote_analyze_sheet.dart';
import 'remote_agent_page.dart';
import 'tools_page.dart';

/// The line of papers on their way into the knowledge base.
class QueuePage extends ConsumerWidget {
  const QueuePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(queueProvider);
    final waiting = ref.watch(waitingPapersProvider);
    final backend = ref.watch(backendProvider);
    final waitsBackend = backend.missing.contains(BackendPart.indexing);
    final library = ref.watch(libraryProvider);
    final settings = ref.watch(settingsProvider);
    final remoteAgent = ref.watch(remoteAgentProvider);
    final nasOk = settings.nasEnabled && settings.hasNasEndpoint;
    final current = library.papers[queue.current];
    final able = waiting.where(backend.canIndex).length;
    final failed = ref.watch(troublesProvider).failed;
    final ready = library.works
        .where((paper) => paper.state == IndexState.ready)
        .length;
    final line = [
      for (final paper in waiting)
        if (paper.id != queue.current) paper,
    ];
    final externalWaiting = [
      for (final paper in line)
        if (!paper.demo) paper,
    ];
    return Scaffold(
      title: '解析与索引',
      body: Builder(
        builder: (context) => PageScroll(
          padding: EdgeInsets.fromLTRB(
            context.listInsets.margin,
            context.contentTopPadding + 4,
            context.listInsets.margin,
            context.bottomInset + 28,
          ),
          child: MotionColumn(
            gap: 18,
            children: [
              const MissingNote(
                key: ValueKey('note'),
                BackendPart.indexing,
                '新导入的论文要等后端接入才能解析、索引和抽取，现在先排着队，不会生成假的知识。只有示例论文会走一遍流程。',
              ),
              Row(
                key: const ValueKey('counts'),
                spacing: 10,
                children: [
                  for (final (label, count) in [
                    ('已整理', ready),
                    ('在排队', waiting.length),
                    ('没有成功', failed.length),
                  ])
                    Expanded(
                      child: Block(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            RollingNumber(
                              '$count',
                              style: AppTextStyle.title1.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                            Text(
                              label,
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(
                                    color: context.colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              if (nasOk)
                Block(
                  key: const ValueKey('remote-agent'),
                  radius: ReadingLayout.cardRadius,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      Row(
                        spacing: 8,
                        children: [
                          Pill(
                            label: remoteAgent.hasOnlineWorker
                                ? '远程 Codex 在线'
                                : '远程 Codex 离线',
                            dot: true,
                            fill: remoteAgent.hasOnlineWorker
                                ? context.colorScheme.successContainer
                                : context.colorScheme.warningContainer,
                            foreground: remoteAgent.hasOnlineWorker
                                ? context.colorScheme.onSuccessContainer
                                : context.colorScheme.onWarningContainer,
                          ),
                          const Spacer(),
                          TextAction(
                            '提示词与任务中心',
                            onPressed: () =>
                                pushPage<void>(context, const RemoteAgentPage()),
                          ),
                        ],
                      ),
                      Text(
                        remoteAgent.hasActiveJobs
                            ? '当前有 ${remoteAgent.activeJobs.length} 个远程解析任务正在执行或排队'
                            : '可直接从手机或电脑远程触发家里电脑的 Codex 解析，自定义模型、思考等级与提示词。',
                        style: AppTextStyle.footnote.of(context).copyWith(
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          if (externalWaiting.isNotEmpty)
                            FilledButton.icon(
                              onPressed: () => unawaited(
                                showRemoteAnalyzeSheet(
                                  context,
                                  ref,
                                  externalWaiting.take(10).toList(),
                                ),
                              ),
                              icon: const GlyphIcon(
                                PaperGlyphs.robot,
                                size: 17,
                              ),
                              label: Text(
                                '用远程 Codex 解析排队文献（${externalWaiting.length > 10 ? 10 : externalWaiting.length} 篇）',
                              ),
                            ),
                          if (remoteAgent.activeJobs.isNotEmpty)
                            TonalButton(
                              glyph: AppGlyphs.logs,
                              label: '查看运行日志',
                              onPressed: () => unawaited(
                                showRemoteJobDetailSheet(
                                  context,
                                  ref,
                                  remoteAgent.activeJobs.first.id,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              SpringSwap(
                key: const ValueKey('now'),
                child: current == null
                    ? _Idle(
                        key: const ValueKey('idle'),
                        text: waiting.isEmpty
                            ? '都整理完了'
                            : able == 0 && waitsBackend
                            ? '排队的都是你自己导入的论文，等后端接入后会自动开始'
                            : able == 0
                            ? '逐页文本已就绪，复制下方清单交给外部 Agent 抽取知识即可'
                            : queue.running
                            ? '马上开始下一篇'
                            : '已暂停，$able 篇可以提取文本',
                        canStart: able > 0 && !queue.running,
                      )
                    : _Current(
                        key: ValueKey(current.id),
                        paper: current,
                        queue: queue,
                      ),
              ),
              if (failed.isNotEmpty)
                Stretch.section(
                  key: const ValueKey('failed'),
                  title: '没有成功',
                  trailing: TextAction(
                    '全部重试',
                    onPressed: () => ref.read(queueProvider.notifier).redo([
                      for (final paper in failed) paper.id,
                    ]),
                  ),
                  child: MotionColumn(
                    gap: 8,
                    children: [
                      for (final paper in failed.take(mostListed))
                        PaperLine(
                          key: ValueKey(paper.id),
                          paper: paper,
                          detail: paper.stateNote.isEmpty
                              ? '没有说明原因'
                              : paper.stateNote,
                          action: TextAction(
                            '重试',
                            onPressed: () => ref
                                .read(queueProvider.notifier)
                                .redo([paper.id]),
                          ),
                        ),
                      if (failed.length > mostListed)
                        MoreNote(failed.length - mostListed),
                    ],
                  ),
                ),
              Stretch.section(
                key: const ValueKey('line'),
                title: '排队',
                trailing: !waitsBackend && readsFolders
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 12,
                        children: [
                          if (externalWaiting.isNotEmpty)
                            TextAction(
                              '复制清单给 Agent',
                              onPressed: () => unawaited(
                                copyText(
                                  AgentWorkspace.indexingBrief(
                                    ref.read(storeProvider),
                                    externalWaiting,
                                  ),
                                  message: '已复制待整理论文路径与 Agent 指引',
                                ),
                              ),
                            ),
                          if (backend is LocalBackend)
                            TextAction(
                              '重新读取索引',
                              onPressed: () => unawaited(
                                backend.reloadExternalChanges().then((count) {
                                  showMessage(
                                    count > 0
                                        ? '已读取外部 Agent 写入的 $count 项更新'
                                        : '已重新读取 index/，暂未发现新写入条目',
                                    level: count > 0
                                        ? BannerLevel.success
                                        : BannerLevel.info,
                                  );
                                }),
                              ),
                            ),
                        ],
                      )
                    : null,
                child: MotionColumn(
                  gap: 8,
                  children: [
                    if (line.isEmpty)
                      const EmptyNote(
                        key: ValueKey('none'),
                        glyph: AppGlyphs.checkDouble,
                        text: '没有论文在排队',
                      ),
                    for (final paper in line.take(mostListed))
                      PaperLine(
                        key: ValueKey(paper.id),
                        paper: paper,
                        detail: backend.canIndex(paper)
                            ? relativeTime(paper.addedAt)
                            : waitsBackend
                            ? '等后端接入'
                            : paper.stateNote.isNotEmpty
                            ? paper.stateNote
                            : '逐页文本已就绪，待外部 Agent 抽取知识',
                      ),
                    if (line.length > mostListed)
                      MoreNote(line.length - mostListed),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Idle extends ConsumerWidget {
  const _Idle({super.key, required this.text, required this.canStart});

  final String text;
  final bool canStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
    width: double.infinity,
    child: Block(
      radius: ReadingLayout.cardRadius,
      padding: ReadingLayout.row,
      child: ConstrainedBox(
        // As high as the button, which does not always stand here.
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: SpringSwap(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  text,
                  key: ValueKey(text),
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            SpringFade(
              visible: canStart,
              child: FilledButton(
                onPressed: canStart
                    ? ref.read(queueProvider.notifier).start
                    : null,
                child: const Text('开始'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Current extends ConsumerWidget {
  const _Current({super.key, required this.paper, required this.queue});

  final Paper paper;
  final QueueState queue;

  static const _stages = [
    IndexState.parsing,
    IndexState.indexing,
    IndexState.extracting,
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final now = queue.progress?.state;
    return Block(
      radius: ReadingLayout.cardRadius,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 14,
        children: [
          SizedBox(
            width: 48,
            height: 64,
            child: PaperCover(paper: paper, radius: 8),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: SpringSize(
                        child: Text(
                          paper.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.subheadline.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                      ),
                    ),
                    TextAction(
                      queue.running ? '暂停' : '继续',
                      onPressed: ref.read(queueProvider.notifier).toggle,
                    ),
                  ],
                ),
                WaveProgress(value: queue.share),
                Row(
                  children: [
                    for (final stage in _stages)
                      Expanded(
                        child: AnimatedDefaultTextStyle(
                          duration: context.motionDuration(midDuration),
                          style: AppTextStyle.caption1
                              .of(context, emphasized: true)
                              .copyWith(
                                color: stage == now
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant.opacity60,
                              ),
                          child: Text(stage.label),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A paper in one line of a list, with what is to be said or done about it.
class PaperLine extends ConsumerWidget {
  const PaperLine({
    super.key,
    required this.paper,
    required this.detail,
    this.action,
    this.isNested = false,
  });

  final Paper paper;
  final String detail;
  final Widget? action;

  /// Whether it lies on a card and not on the page.
  final bool isNested;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Block(
    radius: isNested ? ReadingLayout.insetRadius : ReadingLayout.cardRadius,
    color: isNested ? SurfaceLevel.block.colorOf(context.colorScheme) : null,
    padding: ReadingLayout.inset,
    onPressed: () => showPaper(context, ref, paper.id),
    child: Row(
      spacing: 12,
      children: [
        SizedBox(
          width: 32,
          height: 42,
          child: PaperCover(paper: paper, radius: 6),
        ),
        Expanded(
          child: TextColumn(
            spacing: 2,
            children: [
              ChangingText(
                paper.title,
                style: AppTextStyle.footnote.of(context, emphasized: true),
              ),
              ChangingText(
                detail,
                maxLines: 2,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        ?action,
      ],
    ),
  );
}
