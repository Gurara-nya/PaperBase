import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../tools/agent_page.dart' show PendingNoteCard;

/// Notes and highlights as Markdown, for a note app or a manuscript.
String notesMarkdown(Paper paper, List<Highlight> highlights) => [
  '# ${paper.title}',
  '',
  '${paper.authors.join('、')}${paper.sourceLine.isEmpty ? '' : '，${paper.sourceLine}'}',
  if (paper.note.isNotEmpty) ...['', paper.note],
  if (highlights.isNotEmpty) ...[
    '',
    '## 批注',
    for (final entry in highlights) ...[
      '',
      '> ${entry.quote}（第 ${entry.page} 页）',
      if (entry.note.isNotEmpty) ...['', entry.note],
    ],
  ],
  '',
].join('\n');

class PaperNotes extends ConsumerWidget {
  const PaperNotes({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final highlights = ref.watch(highlightsProvider(paper.id));
    final pending = ref.watch(
      pendingNotesProvider.select(
        (notes) => [
          for (final entry in notes)
            if (entry.paperId == paper.id) entry,
        ],
      ),
    );
    return MotionColumn(
      gap: 18,
      children: [
        if (pending.isNotEmpty)
          Stretch(
            key: const ValueKey('pending-notes'),
            title: 'Agent 建议写入的笔记',
            child: MotionColumn(
              gap: 8,
              children: [
                for (final note in pending)
                  PendingNoteCard(
                    key: ValueKey(note.id),
                    note: note,
                    showsPaper: false,
                  ),
              ],
            ),
          ),
        Stretch(
          key: const ValueKey('note'),
          title: '笔记',
          trailing: SpringFade(
            visible: paper.note.isNotEmpty || highlights.isNotEmpty,
            child: TextAction(
              '复制 Markdown',
              onPressed: () => unawaited(
                copyText(
                  notesMarkdown(paper, highlights),
                  message: '笔记和批注已复制为 Markdown',
                ),
              ),
            ),
          ),
          child: NoteField(key: ValueKey(paper.id), paper: paper),
        ),
        Stretch(
          key: const ValueKey('highlights'),
          title: highlights.isEmpty ? '批注' : '批注 ${highlights.length} 条',
          child: SpringSwap(
            child: highlights.isEmpty
                ? EmptyNote(
                    key: const ValueKey('none'),
                    glyph: PaperGlyphs.highlighter,
                    text: paper.hasFile ? '阅读时选中文字就能划线、写批注' : '补上原文后可以划线',
                  )
                : MotionColumn(
                    key: const ValueKey('some'),
                    gap: 8,
                    children: [
                      for (final entry in highlights)
                        HighlightTile(
                          key: ValueKey(entry.id),
                          highlight: entry,
                        ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// Saves as it is typed in.
class NoteField extends ConsumerWidget {
  const NoteField({super.key, required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextArea(
    value: paper.note,
    hint: '写下想法，随写随存',
    onChanged: (text) => ref
        .read(libraryProvider.notifier)
        .editPaper(paper.id, (own) => own.copyWith(note: text)),
  );
}

class HighlightTile extends ConsumerWidget {
  const HighlightTile({super.key, required this.highlight});

  final Highlight highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(libraryProvider.notifier);
    final colorScheme = context.colorScheme;
    Future<void> annotate() async {
      final text = await askText(
        context,
        title: '批注',
        label: '写点什么',
        value: highlight.note,
        kept: true,
        validator: (_) => null,
      );
      if (text != null) {
        notifier.editHighlight(
          highlight.id,
          (own) => own.copyWith(note: text.trim()),
        );
      }
    }

    List<PopupMenuItem> menu() => [
      PopupMenuItem(
        label: highlight.note.isEmpty ? '写批注…' : '修改批注…',
        glyph: AppGlyphs.edit,
        onPressed: () => unawaited(annotate()),
      ),
      PopupMenuItem(
        label: '颜色',
        glyph: AppGlyphs.palette,
        subItems: [
          for (final (index, name) in highlightNames.indexed)
            PopupMenuItem(
              label: name,
              checked: highlight.color == index,
              onPressed: () => notifier.editHighlight(
                highlight.id,
                (own) => own.copyWith(color: index),
              ),
            ),
        ],
      ),
      PopupMenuItem(
        label: '复制原句',
        glyph: AppGlyphs.copy,
        onPressed: () => unawaited(copyText(highlight.quote)),
      ),
      PopupMenuItem(
        label: '删除',
        glyph: AppGlyphs.delete,
        danger: true,
        onPressed: () => removeHighlight(ref, highlight),
      ),
    ];

    return ContextMenuRegion(
      menuBuilder: (_) => menu(),
      child: Block(
        radius: 18,
        padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 4, 12),
        onPressed: () => readPaper(
          context,
          ref,
          highlight.paperId,
          passage: Passage(
            paperId: highlight.paperId,
            quote: highlight.quote,
            page: highlight.page,
          ),
        ),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 12,
                children: [
                  Expanded(
                    child: TextColumn(
                      spacing: 5,
                      children: [
                        Text(
                          highlight.quote,
                          maxLines: 5,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote.of(context),
                        ),
                        if (highlight.note.isEmpty)
                          const SizedBox(
                            key: ValueKey('note'),
                            width: double.infinity,
                          )
                        else
                          Text(
                            highlight.note,
                            key: const ValueKey('note'),
                            style: AppTextStyle.subheadline.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        Text(
                          '第 ${highlight.page} 页 · ${relativeTime(highlight.createdAt)}',
                          style: AppTextStyle.caption1
                              .of(context)
                              .toTabular
                              .copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  PopupAnchor(
                    popupBuilder: (_) => PopupMenu(items: menu()),
                    targetBuilder: (open) => IconButton(
                      tooltip: '更多',
                      onPressed: open,
                      iconSize: 18,
                      icon: const GlyphIcon(AppGlyphs.more, size: 18),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 4,
              child: AnimatedContainer(
                duration: context.motionDuration(midDuration),
                decoration: ShapeDecoration(
                  color: highlightColors[highlight.color % 4],
                  shape: AppShape.full,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
