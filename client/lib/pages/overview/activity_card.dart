import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/dash/dash.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_cover.dart';

enum _Feed {
  added('最近入库'),
  calls('Agent 调用'),
  reviews('审阅任务');

  const _Feed(this.label);

  final String label;
}

/// The latest of what happened, one list at a time.
class ActivityCard extends ConsumerStatefulWidget {
  const ActivityCard({super.key});

  @override
  ConsumerState<ActivityCard> createState() => _ActivityCardState();
}

class _ActivityCardState extends ConsumerState<ActivityCard> {
  static const _limit = 12;

  var _feed = _Feed.added;

  @override
  Widget build(BuildContext context) {
    final rows = switch (_feed) {
      _Feed.added => _addedRows(),
      _Feed.calls => _callRows(),
      _Feed.reviews => _reviewRows(),
    };
    return DashboardCard(
      padding: DashMetrics.of(context).cardPadding.copyWith(bottom: 0),
      clipBehavior: Clip.antiAlias,
      semanticLabel: '最近动态',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: SegmentedControl<_Feed>(
                segments: [for (final feed in _Feed.values) (feed, feed.label)],
                value: _feed,
                onChanged: (feed) => setState(() => _feed = feed),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: SpringSwap(
              resizes: false,
              lift: 10,
              child: KeyedSubtree(
                key: ValueKey((_feed, rows.isEmpty)),
                child: rows.isEmpty
                    ? EmptyNote(
                        glyph: switch (_feed) {
                          _Feed.added => PaperGlyphs.library,
                          _Feed.calls => PaperGlyphs.robot,
                          _Feed.reviews => PaperGlyphs.review,
                        },
                        text: switch (_feed) {
                          _Feed.added => '还没有论文',
                          _Feed.calls => 'Agent 的每次查询都会记在这里',
                          _Feed.reviews => '还没有审阅任务',
                        },
                      )
                    : DashboardFadeOut(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.only(bottom: 28),
                          child: MotionColumn(gap: 2, children: rows),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _addedRows() {
    final papers = ref.watch(
      libraryProvider.select((state) => state.works.toList()),
    )..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return [
      for (final paper in papers.take(_limit))
        _Row(
          key: ValueKey(paper.id),
          leading: SizedBox(
            width: 30,
            height: 40,
            child: PaperCover(paper: paper, radius: 6),
          ),
          title: paper.title,
          subtitle: [
            paper.authorLine,
            if (paper.year case final year?) '$year',
          ].join(' · '),
          trailing: StatePill(paper: paper),
          time: paper.addedAt,
          onTap: () => showPaper(context, ref, paper.id),
        ),
    ];
  }

  List<Widget> _callRows() {
    final calls = ref.watch(callsProvider);
    return [
      for (final call in calls.take(_limit))
        _Row(
          key: ValueKey((call.time, call.tool, call.query)),
          leading: _Tool(ok: call.ok),
          title: call.query.isEmpty
              ? AgentTool.byId(call.tool)?.label ?? call.tool
              : call.query,
          subtitle: '${call.agent} · ${call.tool}',
          trailing: Text(
            call.ok
                ? '${call.hits} 条 · ${durationText(call.duration)}'
                : '没有完成',
            style: DashboardText.label(context),
          ),
          time: call.time,
          onTap: () => ref.read(navProvider.notifier).to(AppTab.tools),
        ),
    ];
  }

  List<Widget> _reviewRows() {
    final reviews = ref.watch(libraryProvider.select((state) => state.reviews));
    return [
      for (final task in reviews.take(_limit))
        _Row(
          key: ValueKey(task.id),
          leading: const _Tool(ok: true, glyph: PaperGlyphs.review),
          title: task.title,
          subtitle:
              '${task.agent} · ${task.findings.length} 条意见，${task.countOf(Decision.open)} 条待定',
          trailing: Pill(label: task.status.label),
          time: task.createdAt,
          onTap: () {
            ref.read(openReviewProvider.notifier).show(task.id);
            ref.read(navProvider.notifier).to(AppTab.review);
          },
        ),
    ];
  }
}

class _Tool extends StatelessWidget {
  const _Tool({required this.ok, this.glyph = AppGlyphs.search});

  final bool ok;
  final Glyph glyph;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 34,
    child: DecoratedBox(
      decoration: ShapeDecoration(
        color: DashboardColors.of(context).tone,
        shape: AppShape.all(12),
      ),
      child: Center(
        child: GlyphIcon(
          ok ? glyph : AppGlyphs.warning,
          size: 17,
          color: ok
              ? context.colorScheme.onSurfaceVariant
              : context.colorScheme.error,
        ),
      ),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.time,
    required this.onTap,
  });

  final Widget leading;
  final String title;
  final String subtitle;
  final Widget trailing;
  final DateTime time;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return PressSurface(
      fill: Colors.transparent,
      shape: AppShape.all(14),
      childFills: true,
      onPressed: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Fades with the room there is instead of vanishing at a width.
            final room = ((constraints.maxWidth - 460) / 60).clamp(0.0, 1.0);
            return Row(
              spacing: 12,
              children: [
                leading,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ChangingText(
                        title,
                        style: DashboardText.rowTitle(context),
                      ),
                      ChangingText(
                        subtitle,
                        style: DashboardText.label(context),
                      ),
                    ],
                  ),
                ),
                trailing,
                if (room > 0)
                  ClipRect(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      widthFactor: room,
                      child: Opacity(
                        opacity: room,
                        child: SizedBox(
                          width: 84,
                          child: Text(
                            relativeTime(time),
                            textAlign: TextAlign.end,
                            maxLines: 1,
                            style: DashboardText.label(context),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
