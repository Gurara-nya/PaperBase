import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/messages.dart';
import '../model/model.dart';
import '../pages/notes/memo_actions.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import 'marks.dart';
import 'open.dart';

/// A sentence as it stands in a paper, which opens at that place when tapped.
class PassageTile extends ConsumerWidget {
  const PassageTile({
    super.key,
    required this.passage,
    this.stance,
    this.note = '',
    this.matched = const [],
    this.namesPaper = true,
    this.level = SurfaceLevel.block,
    this.glyph = PaperGlyphs.quote,
    this.trailing,
  });

  final Passage passage;
  final Stance? stance;

  /// What the backend adds to the sentence.
  final String note;

  /// Words to set off within the sentence.
  final List<String> matched;
  final bool namesPaper;
  final SurfaceLevel level;

  /// Before a sentence without a stance.
  final Glyph glyph;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final paper = ref.watch(paperProvider(passage.paperId));
    final colors = stance == null ? null : stanceColorsOf(colorScheme, stance!);
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    return ContextMenuRegion(
      menuItems: [
        PopupMenuItem(
          label: '在原文中打开',
          glyph: PaperGlyphs.openBook,
          onPressed: paper == null
              ? null
              : () => readPaper(context, ref, paper.id, passage: passage),
        ),
        PopupMenuItem(
          label: '引用到笔记',
          glyph: AppGlyphs.compose,
          onPressed: () =>
              addToMemo(context, ref, [MemoSource.passage(passage, paper)]),
        ),
        PopupMenuItem(
          label: passage.quote.isEmpty ? '复制页码和出处' : '复制这句话和出处',
          glyph: AppGlyphs.copy,
          onPressed: () => copyText(
            '${passage.quote.isEmpty ? passage.section : "“${passage.quote}”"}（${paper?.shortName ?? '未知论文'}，第 ${passage.page} 页）',
          ),
        ),
      ],
      child: PressSurface(
        fill: level.colorOf(colorScheme),
        shape: AppShape.all(ReadingLayout.insetRadius),
        childFills: true,
        onPressed: paper == null
            ? null
            : () => readPaper(context, ref, paper.id, passage: passage),
        child: Padding(
          padding: ReadingLayout.inset,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: ReadingLayout.gap,
            children: [
              if (colors != null)
                Tooltip(
                  message: stance!.label,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: colors.fill,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: GlyphIcon(
                        stanceGlyphOf(stance!),
                        size: 13,
                        color: colors.ink,
                      ),
                    ),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: GlyphIcon(
                    glyph,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              Expanded(
                child: TextColumn(
                  spacing: 6,
                  children: [
                    if (note.isNotEmpty)
                      ChangingText(
                        note,
                        maxLines: null,
                        style: AppTextStyle.subheadline.of(context),
                      ),
                    if (passage.quote.isNotEmpty)
                      Text.rich(
                        _marked(
                          passage.quote,
                          matched,
                          AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: colorScheme.onSurfaceVariant),
                          colorScheme,
                        ),
                      ),
                    Row(
                      spacing: 6,
                      children: [
                        if (namesPaper)
                          Flexible(
                            flex: 3,
                            child: SwapText(
                              paper == null
                                  ? '论文已不在库中'
                                  : '${paper.shortName} · ${paper.title}',
                              style: caption,
                            ),
                          ),
                        Flexible(
                          flex: 2,
                          child: Text(
                            [
                              '${namesPaper ? '· ' : ''}第 ${passage.page} 页',
                              if (passage.section.isNotEmpty) passage.section,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (trailing != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: trailing,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

TextSpan _marked(
  String text,
  List<String> words,
  TextStyle style,
  ColorScheme colorScheme,
) {
  final wanted = [
    for (final word in words)
      if (word.trim().length > 1) RegExp.escape(word.trim()),
  ];
  if (wanted.isEmpty) {
    return TextSpan(text: text, style: style);
  }
  final spans = <TextSpan>[];
  var end = 0;
  for (final match in RegExp(
    wanted.join('|'),
    caseSensitive: false,
  ).allMatches(text)) {
    if (match.start > end) {
      spans.add(TextSpan(text: text.substring(end, match.start)));
    }
    spans.add(
      TextSpan(
        text: match.group(0),
        style: TextStyle(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w600,
          backgroundColor: colorScheme.primary.opacity12,
        ),
      ),
    );
    end = match.end;
  }
  spans.add(TextSpan(text: text.substring(end)));
  return TextSpan(style: style, children: spans);
}
