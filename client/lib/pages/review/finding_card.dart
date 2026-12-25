import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/marks.dart';

/// Takes a finding on or lets it go; asked for again, it is open once more.
void decide(WidgetRef ref, String taskId, Finding finding, Decision decision) =>
    ref
        .read(libraryProvider.notifier)
        .editFinding(
          taskId,
          finding.id,
          (own) => own.copyWith(
            decision: own.decision == decision ? Decision.open : decision,
          ),
        );

/// One finding in the list, with the two answers to it at hand.
class FindingCard extends ConsumerWidget {
  const FindingCard({
    super.key,
    required this.taskId,
    required this.finding,
    required this.selected,
    required this.onPressed,
  });

  final String taskId;
  final Finding finding;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final colors = verdictColorsOf(colorScheme, finding.verdict);
    final dropped = finding.decision == Decision.dismissed;
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    return PressSurface(
      fill: SurfaceLevel.card.colorOf(colorScheme),
      shape: AppShape.all(20),
      side: BorderSide(
        color: colorScheme.primary.withValues(alpha: selected ? 1 : 0),
        width: 2.5,
      ),
      childFills: true,
      onPressed: onPressed,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 13, 10, 13),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Expanded(
              child: AnimatedOpacity(
                duration: context.motionDuration(midDuration),
                opacity: dropped ? 0.45 : 1,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: colors.fill,
                        shape: AppShape.circle,
                      ),
                      child: SizedBox.square(
                        dimension: 32,
                        child: Center(
                          child: GlyphIcon(
                            verdictGlyphOf(finding.verdict),
                            size: 17,
                            color: colors.ink,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: TextColumn(
                        spacing: 3,
                        children: [
                          Text(
                            finding.title,
                            style: AppTextStyle.subheadline.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                          if (finding.passage.quote.isNotEmpty)
                            Text(
                              finding.passage.quote,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          Text(
                            [
                              finding.verdict.label,
                              '第 ${finding.passage.page} 页',
                              if (finding.evidence.isNotEmpty)
                                '${finding.evidence.length} 条库内证据',
                            ].join(' · '),
                            style: caption,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            DecisionButtons(taskId: taskId, finding: finding),
          ],
        ),
      ),
    );
  }
}

/// 采纳 and 忽略 as two round marks.
class DecisionButtons extends ConsumerWidget {
  const DecisionButtons({
    super.key,
    required this.taskId,
    required this.finding,
  });

  final String taskId;
  final Finding finding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    Widget button(
      Decision decision,
      Glyph glyph,
      String tooltip,
      Color fill,
      Color ink,
    ) {
      final on = finding.decision == decision;
      return Tooltip(
        message: tooltip,
        child: Semantics(
          toggled: on,
          child: PressSurface(
            fill: on ? fill : SurfaceLevel.block.colorOf(colorScheme),
            foreground: on ? ink : colorScheme.onSurfaceVariant,
            shape: AppShape.circle,
            onPressed: () => decide(ref, taskId, finding, decision),
            child: SizedBox.square(
              dimension: 34,
              child: Center(child: GlyphIcon(glyph, size: 17)),
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        button(
          Decision.accepted,
          AppGlyphs.check,
          finding.decision == Decision.accepted ? '取消采纳' : '采纳',
          colorScheme.primary,
          colorScheme.onPrimary,
        ),
        button(
          Decision.dismissed,
          AppGlyphs.close,
          finding.decision == Decision.dismissed ? '取消忽略' : '忽略',
          colorScheme.onSurfaceVariant,
          SurfaceLevel.card.colorOf(colorScheme),
        ),
      ],
    );
  }
}
