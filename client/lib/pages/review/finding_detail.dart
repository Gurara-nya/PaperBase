import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/marks.dart';
import '../../widgets/passages.dart';

/// All there is to a finding: the sentence it is about, the opinion, what it
/// rests on, and the user's own words for it.
class FindingDetail extends ConsumerWidget {
  const FindingDetail({
    super.key,
    required this.taskId,
    required this.finding,
    this.demo = false,
  });

  final String taskId;
  final Finding finding;
  final bool demo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = verdictColorsOf(context.colorScheme, finding.verdict);
    final body = AppTextStyle.subheadline.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 18,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 10,
          children: [
            MotionWrap(
              runSpacing: 6,
              children: [
                Pill(
                  key: const ValueKey('verdict'),
                  label: finding.verdict.label,
                  glyph: verdictGlyphOf(finding.verdict),
                  fill: colors.fill,
                  foreground: colors.ink,
                ),
                Pill(
                  key: const ValueKey('severity'),
                  label: finding.severity.label,
                  fill: SurfaceLevel.inset.colorOf(context.colorScheme),
                ),
                if (demo) const DemoMark(key: ValueKey('demo')),
              ],
            ),
            SelectableText(
              finding.title,
              style: AppTextStyle.title3.of(context, emphasized: true),
            ),
          ],
        ),
        Stretch(
          title: '稿件原文',
          child: PassageTile(
            passage: finding.passage,
            namesPaper: false,
            level: SurfaceLevel.card,
          ),
        ),
        if (finding.comment.isNotEmpty)
          Stretch(
            title: '意见',
            child: Block(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  SelectableText(finding.comment, style: body),
                  if (finding.suggestion.isNotEmpty)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: GlyphIcon(
                            PaperGlyphs.lightbulb,
                            size: 17,
                            color: context.colorScheme.primary,
                          ),
                        ),
                        Expanded(
                          child: SelectableText(
                            finding.suggestion,
                            style: body,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        if (finding.evidence.isEmpty)
          Stretch(
            title: '依据',
            child: Block(
              child: Text(
                finding.verdict == Verdict.inconsistent
                    ? '来自稿件自身前后对照，没有用到库内论文'
                    : '库内没有找到相关原文，这条意见需要你自己判断',
                style: body.copyWith(
                  color: context.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          Stretch(
            title: '库内证据',
            child: Column(
              spacing: 8,
              children: [
                for (final entry in finding.evidence)
                  PassageTile(
                    passage: entry.passage,
                    stance: entry.stance,
                    note: entry.note,
                    level: SurfaceLevel.card,
                  ),
              ],
            ),
          ),
        Stretch(
          title: '我的写法',
          child: TextArea(
            value: finding.reply,
            hint: '写了就用这段代替上面的意见，一起导出',
            onChanged: (text) => ref
                .read(libraryProvider.notifier)
                .editFinding(
                  taskId,
                  finding.id,
                  (own) => own.copyWith(reply: text),
                ),
          ),
        ),
      ],
    );
  }
}
