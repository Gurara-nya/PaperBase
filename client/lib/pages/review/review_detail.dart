import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/files.dart';
import '../../app/messages.dart';
import '../../data/backend.dart';
import '../../data/review_report.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/count_chip.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/split_pane.dart';
import 'finding_card.dart';
import 'finding_detail.dart';
import 'review_page.dart';

/// One review as it runs and after: its findings, worked through one by one.
class ReviewDetailPage extends ConsumerStatefulWidget {
  const ReviewDetailPage({super.key, required this.taskId});

  final String taskId;

  @override
  ConsumerState<ReviewDetailPage> createState() => _ReviewDetailPageState();
}

class _ReviewDetailPageState extends ConsumerState<ReviewDetailPage> {
  Decision? _only;
  String? _selected;
  var _placed = false;
  final _keys = <String, GlobalKey>{};
  ReviewTask? _last;

  ReviewTask? _find(Library library) =>
      library.reviews.where((entry) => entry.id == widget.taskId).firstOrNull;

  /// In the order they are worked through.
  List<Finding> _shown(ReviewTask task) => [
    for (final severity in Severity.values)
      for (final finding in task.findings)
        if (finding.severity == severity &&
            (_only == null ||
                finding.decision == _only ||
                // What was just decided stays put until another is picked.
                finding.id == _selected))
          finding,
  ];

  void _select(Finding finding, {required bool wide}) {
    if (wide) {
      setState(() => _selected = _selected == finding.id ? null : finding.id);
      return;
    }
    unawaited(
      showSheet<void>(
        context: context,
        builder: (_) =>
            _FindingSheet(taskId: widget.taskId, findingId: finding.id),
      ),
    );
  }

  /// Goes [by] findings on and brings that one into view.
  void _step(ReviewTask task, int by) {
    final shown = _shown(task);
    if (shown.isEmpty) {
      return;
    }
    final at = shown.indexWhere((finding) => finding.id == _selected);
    final next =
        shown[at < 0
            ? (by > 0 ? 0 : shown.length - 1)
            : (at + by).clamp(0, shown.length - 1)];
    setState(() => _selected = next.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final place = _keys[next.id]?.currentContext;
      if (place != null && place.mounted) {
        unawaited(
          Scrollable.ensureVisible(
            place,
            alignment: 0.35,
            duration: context.motionDuration(commonDuration),
            curve: Easing.emphasizedDecelerate,
          ),
        );
      }
    });
  }

  KeyEventResult _handleKey(ReviewTask task, KeyEvent event) {
    if (event is KeyUpEvent ||
        FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<EditableText>() !=
            null) {
      return KeyEventResult.ignored;
    }
    final finding = task.findings
        .where((entry) => entry.id == _selected)
        .firstOrNull;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.keyJ:
        _step(task, 1);
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.keyK:
        _step(task, -1);
      case LogicalKeyboardKey.keyA when finding != null:
        decide(ref, task.id, finding, Decision.accepted);
      case LogicalKeyboardKey.keyX when finding != null:
        decide(ref, task.id, finding, Decision.dismissed);
      case LogicalKeyboardKey.escape when _selected != null:
        setState(() => _selected = null);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _report(ReviewTask task, {required bool all}) {
    final library = ref.read(libraryProvider);
    return reviewMarkdown(
      task,
      task.findings.where(
        (finding) => all
            ? finding.decision != Decision.dismissed
            : finding.decision == Decision.accepted,
      ),
      library.papers,
      collections: {
        for (final entry in library.collections) entry.id: entry.name,
      },
    );
  }

  Future<void> _save(ReviewTask task, {required bool all}) => saveText(
    _report(task, all: all),
    name: '${task.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ')}.md',
    mimeType: 'text/markdown',
    title: '导出审稿意见',
    done: '审稿意见已导出',
  );

  List<PopupMenuItem> _exportItems(ReviewTask task) {
    final accepted = task.countOf(Decision.accepted);
    final kept = task.findings.length - task.countOf(Decision.dismissed);
    return [
      PopupMenuItem(
        label: '复制已采纳的',
        detail: '$accepted 条',
        glyph: AppGlyphs.copy,
        onPressed: accepted == 0
            ? null
            : () => unawaited(
                copyText(_report(task, all: false), message: '审稿意见已复制'),
              ),
      ),
      PopupMenuItem(
        label: '导出已采纳的',
        detail: '$accepted 条',
        glyph: AppGlyphs.export,
        onPressed: accepted == 0
            ? null
            : () => unawaited(_save(task, all: false)),
      ),
      PopupMenuItem(
        label: '导出全部，忽略的除外',
        detail: '$kept 条',
        glyph: AppGlyphs.export,
        onPressed: kept == 0 ? null : () => unawaited(_save(task, all: true)),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    // A page that leaves because its review was deleted still shows it.
    final leaving = !(ModalRoute.of(context)?.isActive ?? true);
    final task =
        ref.watch(libraryProvider.select(_find)) ?? (leaving ? _last : null);
    _last = task;
    return StateSwap(
      state: task == null,
      child: task == null
          ? const Scaffold(
              title: '审阅',
              body: EmptyState(glyph: PaperGlyphs.review, title: '这次审阅已经删除'),
            )
          : _panes(task),
    );
  }

  Widget _panes(ReviewTask task) {
    final manuscript = ref.watch(paperProvider(task.manuscriptId));
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= libraryPaneWidth;
        if (!_placed) {
          // A finished review opens on what weighs most.
          _placed = true;
          if (wide && task.status != ReviewStatus.running) {
            _selected = _shown(task).firstOrNull?.id;
          }
        }
        final finding = task.findings
            .where((entry) => entry.id == _selected)
            .firstOrNull;
        // Not taken up again by the like of it in a new run.
        _selected = finding?.id;
        return Focus(
          autofocus: true,
          onKeyEvent: (_, event) => _handleKey(task, event),
          child: SplitPane(
            open: wide && finding != null,
            width: 440,
            page: Scaffold(
              title: task.title,
              iconActions: [
                IconButtonData(
                  glyph: PaperGlyphs.openBook,
                  tooltip: '读稿件',
                  onPressed: manuscript == null || !manuscript.hasFile
                      ? null
                      : () => readPaper(context, ref, manuscript.id),
                ),
                IconButtonData(
                  glyph: AppGlyphs.export,
                  tooltip: '导出意见',
                  onPressed: null,
                  menuItems: () => _exportItems(task),
                ),
                IconButtonData(
                  glyph: AppGlyphs.more,
                  tooltip: '更多',
                  onPressed: null,
                  menuItems: () => reviewMenuItems(
                    context,
                    ref,
                    task,
                    onRemoved: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
              body: Builder(
                builder: (context) => _list(context, task, wide: wide),
              ),
            ),
            pane: finding == null
                ? null
                : PaneFrame(
                    contentKey: finding.id,
                    onClose: () => setState(() => _selected = null),
                    actions: [
                      DecisionButtons(taskId: task.id, finding: finding),
                      const SizedBox(width: 6),
                    ],
                    child: FindingDetail(
                      taskId: task.id,
                      finding: finding,
                      demo: task.demo,
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget _list(BuildContext context, ReviewTask task, {required bool wide}) {
    final running = task.status == ReviewStatus.running;
    final shown = _shown(task);
    final open = task.countOf(Decision.open);
    return PageScroll(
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Summary(task: task),
              const SizedBox(height: 14),
              SpringReveal(
                visible: task.findings.isNotEmpty,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: MotionWrap(
                    children: [
                      CountChip(
                        key: const ValueKey('all'),
                        label: '全部',
                        count: task.findings.length,
                        selected: _only == null,
                        onPressed: () => setState(() => _only = null),
                      ),
                      for (final decision in Decision.values)
                        CountChip(
                          key: ValueKey(decision),
                          label: decision.label,
                          count: task.countOf(decision),
                          selected: _only == decision,
                          onPressed: () => setState(
                            () => _only = _only == decision ? null : decision,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              MotionColumn(
                gap: 8,
                children: [
                  for (final severity in Severity.values) ...[
                    if (shown.any((finding) => finding.severity == severity))
                      Padding(
                        key: ValueKey(severity),
                        padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                        child: Text(
                          severity.label,
                          style: AppTextStyle.footnote
                              .of(context, emphasized: true)
                              .copyWith(
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                    for (final finding in shown)
                      if (finding.severity == severity)
                        KeyedSubtree(
                          key: ValueKey(finding.id),
                          child: FindingCard(
                            key: _keys.putIfAbsent(finding.id, GlobalKey.new),
                            taskId: task.id,
                            finding: finding,
                            selected: wide && finding.id == _selected,
                            onPressed: () => _select(finding, wide: wide),
                          ),
                        ),
                  ],
                  if (shown.isEmpty)
                    Padding(
                      key: ValueKey((
                        'none',
                        task.status,
                        task.findings.isEmpty,
                      )),
                      padding: const EdgeInsets.only(top: 28),
                      child: EmptyNote(
                        glyph: PaperGlyphs.review,
                        text: task.findings.isNotEmpty
                            ? '这一类没有意见'
                            : switch (task.status) {
                                ReviewStatus.running => '有了意见会马上出现在这里',
                                ReviewStatus.stopped => '停在了半路，还没有意见',
                                ReviewStatus.done => '没有找到需要指出的问题',
                              },
                      ),
                    ),
                  if (!running &&
                      open == 0 &&
                      task.countOf(Decision.accepted) > 0)
                    Padding(
                      key: const ValueKey('ready'),
                      padding: const EdgeInsets.only(top: 14),
                      child: Row(
                        spacing: 12,
                        children: [
                          Expanded(
                            child: Text(
                              '都看过了，可以导出 ${task.countOf(Decision.accepted)} 条意见',
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(
                                    color: context.colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                          TonalButton(
                            glyph: AppGlyphs.export,
                            label: '导出 Markdown',
                            onPressed: () => unawaited(_save(task, all: false)),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the review stands, and what it was told to do.
class _Summary extends ConsumerWidget {
  const _Summary({required this.task});

  final ReviewTask task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final library = ref.watch(libraryProvider);
    final names = {
      for (final entry in library.collections) entry.id: entry.name,
    };
    final scope = [for (final id in task.scope) ?names[id]];
    final running = task.status == ReviewStatus.running;
    final facts = [
      if (task.agent.isNotEmpty) task.agent,
      '取证范围：${scope.isEmpty ? '全部文库' : scope.join('、')}',
      [for (final check in task.checks) check.label].join('、'),
      if (!running && task.elapsed > Duration.zero)
        '用时 ${durationText(task.elapsed)}',
    ].join(' · ');
    final caption = AppTextStyle.footnote
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    return Block(
      radius: 24,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 10,
            children: [
              Expanded(
                child: ChangingText(
                  library.papers[task.manuscriptId]?.title ?? '稿件已不在库中',
                  maxLines: 2,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
              ),
              if (task.demo) const DemoMark(),
              ReviewStatusPill(status: task.status),
            ],
          ),
          const SizedBox(height: 4),
          SpringSwap(
            child: Text(facts, key: ValueKey(facts), style: caption),
          ),
          SpringReveal(
            visible: task.status == ReviewStatus.stopped,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                task.trouble.isEmpty
                    ? '没有审完，意见可能不全'
                    : '没有审完，意见可能不全。原因：${task.trouble}',
                style: caption.copyWith(color: colorScheme.error),
              ),
            ),
          ),
          SpringReveal(
            visible: running,
            child: Padding(
              padding: const EdgeInsets.only(top: 16),
              child: _Steps(step: task.step),
            ),
          ),
          const SizedBox(height: 14),
          VerdictCounts(task: task),
        ],
      ),
    );
  }
}

/// The steps of a review, the one under way named in full.
class _Steps extends StatelessWidget {
  const _Steps({required this.step});

  final int step;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SpringBuilder(
      value: step.toDouble(),
      spring: Springs.size,
      builder: (context, now, _) => LayoutBuilder(
        builder: (context, constraints) {
          final names = constraints.maxWidth >= 560;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 6,
                children: [
                  for (var index = 0; index < reviewSteps.length; index++)
                    Expanded(
                      child: _StepBar(share: (now - index + 0.5).clamp(0, 1)),
                    ),
                ],
              ),
              if (names)
                Row(
                  spacing: 6,
                  children: [
                    for (final (index, label) in reviewSteps.indexed)
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption1
                              .of(context, emphasized: true)
                              .copyWith(
                                color: Color.lerp(
                                  colorScheme.onSurfaceVariant,
                                  colorScheme.primary,
                                  (1 - (now - index).abs()).clamp(0, 1),
                                ),
                              ),
                        ),
                      ),
                  ],
                )
              else
                SpringSwap(
                  child: Text(
                    reviewSteps[step.clamp(0, reviewSteps.length - 1)],
                    key: ValueKey(step),
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: colorScheme.primary),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _StepBar extends StatelessWidget {
  const _StepBar({required this.share});

  final double share;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SizedBox(
      height: 6,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: SurfaceLevel.inset.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: FractionallySizedBox(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: share,
          child: DecoratedBox(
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

class _FindingSheet extends ConsumerWidget {
  const _FindingSheet({required this.taskId, required this.findingId});

  final String taskId;
  final String findingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final task = ref.watch(
      libraryProvider.select(
        (state) =>
            state.reviews.where((entry) => entry.id == taskId).firstOrNull,
      ),
    );
    final finding = task?.findings
        .where((entry) => entry.id == findingId)
        .firstOrNull;
    return Scaffold(
      title: '意见',
      actions: [
        if (finding != null) DecisionButtons(taskId: taskId, finding: finding),
      ],
      body: Builder(
        builder: (context) => SingleChildScrollView(
          controller: sheetScrollController(context),
          padding: EdgeInsets.fromLTRB(
            20,
            context.contentTopPadding + 4,
            20,
            context.bottomInset + 24,
          ),
          child: SpringSwap(
            child: finding == null
                ? const EmptyNote(
                    key: ValueKey('gone'),
                    glyph: PaperGlyphs.review,
                    text: '这条意见已被新的审阅结果替换',
                  )
                : FindingDetail(
                    key: const ValueKey('finding'),
                    taskId: taskId,
                    finding: finding,
                    demo: task?.demo ?? false,
                  ),
          ),
        ),
      ),
    );
  }
}
