import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/routes.dart';
import '../../data/backend.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/paper_cover.dart';
import 'new_review.dart';
import 'review_detail.dart';

/// Every review of a manuscript against the library.
class ReviewPage extends ConsumerStatefulWidget {
  const ReviewPage({super.key});

  @override
  ConsumerState<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends ConsumerState<ReviewPage> {
  @override
  void initState() {
    super.initState();
    if (ref.read(openReviewProvider) case final id?) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _open(id));
    }
  }

  void _open(String id) {
    if (!mounted) {
      return;
    }
    // Taken: the next request for the same review has to be noticed again.
    ref.read(openReviewProvider.notifier).show(null);
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(pushPage<void>(context, ReviewDetailPage(taskId: id)));
  }

  Future<void> _create() async {
    final id = await showNewReview(context);
    if (id != null) {
      _open(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(openReviewProvider, (_, id) {
      if (id != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _open(id));
      }
    });
    final reviews = ref.watch(libraryProvider.select((state) => state.reviews));
    return Scaffold(
      title: '审阅',
      primaryAction: IconButtonData(
        glyph: AppGlyphs.add,
        tooltip: '新建审阅',
        onPressed: () => unawaited(_create()),
      ),
      body: Builder(
        builder: (context) => SpringSwap(
          resizes: false,
          child: reviews.isEmpty
              ? EmptyState(
                  key: const ValueKey('none'),
                  glyph: PaperGlyphs.review,
                  title: '还没有审阅',
                  detail: '选一篇稿件，逐条到你的论文库里找证据。\n意见都能点开原文核对，采不采纳由你定。',
                  action: FilledButton(
                    onPressed: () => unawaited(_create()),
                    child: const Text('新建审阅'),
                  ),
                )
              : PageScroll(
                  key: const ValueKey('list'),
                  padding: EdgeInsets.fromLTRB(
                    20,
                    context.contentTopPadding + 4,
                    20,
                    context.bottomInset + 32,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1040),
                      child: MotionColumn(
                        gap: 12,
                        children: [
                          for (final task in reviews)
                            ReviewCard(
                              key: ValueKey(task.id),
                              task: task,
                              onPressed: () => _open(task.id),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// What can be done with a review as a whole.
List<PopupMenuItem> reviewMenuItems(
  BuildContext context,
  WidgetRef ref,
  ReviewTask task, {
  VoidCallback? onRemoved,
}) {
  final running = task.status == ReviewStatus.running;
  final manuscript = ref.read(libraryProvider).papers[task.manuscriptId];
  final backend = ref.read(backendProvider);
  final canRun = manuscript != null && backend.canReview(manuscript);
  final waitsService = backend.missing.contains(BackendPart.service);
  return [
    PopupMenuItem(
      label: '改名',
      glyph: AppGlyphs.edit,
      onPressed: () async {
        final title = await askText(
          context,
          title: '审阅名称',
          label: '名称',
          value: task.title,
          validator: (text) => (text ?? '').trim().isEmpty ? '不能为空' : null,
        );
        if (title != null) {
          final now = ref
              .read(libraryProvider)
              .reviews
              .where((entry) => entry.id == task.id)
              .firstOrNull;
          if (now != null) {
            ref
                .read(libraryProvider.notifier)
                .putReview(now.copyWith(title: title.trim()));
          }
        }
      },
    ),
    if (running)
      PopupMenuItem(
        label: '停止',
        glyph: AppGlyphs.block,
        onPressed: () => ref.read(reviewRunnerProvider.notifier).stop(task.id),
      )
    else
      PopupMenuItem(
        label: '重新审阅',
        detail: canRun
            ? null
            : waitsService
            ? '要等后端接入'
            : '由外部 Agent 提交',
        glyph: AppGlyphs.refresh,
        onPressed: !canRun
            ? null
            : () async {
                final agreed =
                    task.findings.every(
                      (finding) =>
                          finding.decision == Decision.open &&
                          finding.reply.isEmpty,
                    ) ||
                    await confirm(
                      context,
                      title: '重新审阅',
                      message: '现有的意见连同你的取舍和改写都会被新结果替换。',
                      action: '重新审阅',
                      destructive: true,
                    );
                if (agreed) {
                  ref.read(reviewRunnerProvider.notifier).start(task);
                }
              },
      ),
    PopupMenuItem(
      label: '删除',
      glyph: AppGlyphs.delete,
      danger: true,
      onPressed: () async {
        final agreed = await confirm(
          context,
          title: '删除审阅',
          message: '“${task.title}”的意见和你的取舍会一起删除，稿件保留。',
          action: '删除',
          destructive: true,
        );
        if (agreed) {
          onRemoved?.call();
          if (running) {
            ref.read(reviewRunnerProvider.notifier).stop(task.id);
          }
          ref.read(libraryProvider.notifier).removeReview(task.id);
        }
      },
    ),
  ];
}

class ReviewCard extends ConsumerWidget {
  const ReviewCard({super.key, required this.task, required this.onPressed});

  final ReviewTask task;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final manuscript = ref.watch(paperProvider(task.manuscriptId));
    final running = task.status == ReviewStatus.running;
    final caption = AppTextStyle.footnote
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    final settled = task.findings.length - task.countOf(Decision.open);
    final facts = [
      if (task.agent.isNotEmpty) task.agent,
      relativeTime(task.createdAt),
      if (running)
        reviewSteps[task.step.clamp(0, reviewSteps.length - 1)]
      else if (task.findings.isNotEmpty)
        settled == task.findings.length
            ? '全部看过'
            : '已看 $settled / ${task.findings.length}',
    ].join(' · ');
    return ContextMenuRegion(
      menuBuilder: (_) => reviewMenuItems(context, ref, task),
      child: PressSurface(
        fill: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.all(24),
        childFills: true,
        onPressed: onPressed,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 18, 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              SizedBox(
                width: 60,
                height: 80,
                child: SpringSwap(
                  resizes: false,
                  child: manuscript == null
                      ? const SizedBox.expand(key: ValueKey('none'))
                      : PaperCover(
                          key: ValueKey(manuscript.id),
                          paper: manuscript,
                          radius: 9,
                        ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      spacing: 10,
                      children: [
                        Expanded(
                          child: ChangingText(
                            task.title,
                            style: AppTextStyle.body.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                        if (task.demo) const DemoMark(),
                        ReviewStatusPill(status: task.status),
                      ],
                    ),
                    const SizedBox(height: 2),
                    ChangingText(
                      manuscript?.title ?? '稿件已不在库中',
                      style: caption,
                    ),
                    const SizedBox(height: 10),
                    SpringReveal(
                      visible: running,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: WaveProgress(value: reviewShare(task)),
                      ),
                    ),
                    VerdictCounts(task: task),
                    const SizedBox(height: 6),
                    SpringSwap(
                      child: Text(facts, key: ValueKey(facts), style: caption),
                    ),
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

/// How far a running review is, 0 … 1.
double reviewShare(ReviewTask task) => task.status == ReviewStatus.done
    ? 1
    : ((task.step + 0.5) / reviewSteps.length).clamp(0.0, 1.0);

class ReviewStatusPill extends StatelessWidget {
  const ReviewStatusPill({super.key, required this.status});

  final ReviewStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final (fill, ink) = switch (status) {
      ReviewStatus.running => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      ReviewStatus.stopped => (
        SurfaceLevel.block.colorOf(scheme),
        scheme.onSurfaceVariant,
      ),
      ReviewStatus.done => (scheme.successContainer, scheme.onSuccessContainer),
    };
    return SpringSwap(
      axis: Axis.horizontal,
      alignment: AlignmentDirectional.centerEnd,
      child: Pill(
        key: ValueKey(status),
        label: status.label,
        dot: true,
        fill: fill,
        foreground: ink,
      ),
    );
  }
}

/// How many findings came out which way.
class VerdictCounts extends StatelessWidget {
  const VerdictCounts({super.key, required this.task});

  final ReviewTask task;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final style = AppTextStyle.footnote.of(context, emphasized: true).toTabular;
    return MotionWrap(
      spacing: 16,
      runSpacing: 6,
      children: [
        for (final verdict in Verdict.values)
          Builder(
            key: ValueKey(verdict),
            builder: (context) {
              final count = task.findings
                  .where((finding) => finding.verdict == verdict)
                  .length;
              return AnimatedOpacity(
                duration: context.motionDuration(midDuration),
                opacity: count == 0 ? 0.45 : 1,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 5,
                  children: [
                    GlyphIcon(
                      verdictGlyphOf(verdict),
                      size: 15,
                      color: count == 0
                          ? colorScheme.onSurfaceVariant
                          : verdictColorsOf(colorScheme, verdict).mark,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      spacing: 5,
                      children: [
                        Text(
                          verdict.label,
                          style: AppTextStyle.footnote.of(context),
                        ),
                        RollingNumber('$count', style: style),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
