import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/theme.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/academic_markdown.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/passages.dart';
import '../notes/memo_actions.dart';
import '../notes/polish_sheet.dart';
import '../reader/reader_chat.dart';
import '../tools/agent_page.dart' show PendingNoteCard;

/// Notes, highlights, and archived Q&A records as Markdown.
String notesMarkdown(
  Paper paper,
  List<Highlight> highlights, [
  List<PaperQaRecord> qaRecords = const [],
]) => [
  '# ${paper.title}',
  '',
  '${paper.authors.join('、')}${paper.sourceLine.isEmpty ? '' : '，${paper.sourceLine}'}',
  if (paper.note.isNotEmpty) ...['', paper.note],
  if (highlights.isNotEmpty) ...[
    '',
    '## 批注',
    for (final entry in highlights) ...[
      '',
      entry.isBookmark
          ? '- ${entry.displayText}'
          : '> ${entry.quote}（第 ${entry.page} 页）',
      if (entry.note.isNotEmpty) ...['', entry.note],
    ],
  ],
  if (qaRecords.isNotEmpty) ...[
    '',
    '## 问答记录',
    for (final qa in qaRecords) ...[
      '',
      '### Q: ${qa.question}',
      '',
      qa.answer,
      for (final (idx, p) in qa.passages.indexed)
        if(p.quote.isEmpty)
          '- [${idx + 1}] 第 ${p.page} 页 · ${p.section.isEmpty ? "PDF 原页" : p.section}'
        else
          '- [${idx + 1}] 第 ${p.page} 页：「${p.quote}」',
    ],
  ],
  '',
].join('\n');

class PaperNotes extends ConsumerStatefulWidget {
  const PaperNotes({super.key, required this.paper});

  final Paper paper;

  @override
  ConsumerState<PaperNotes> createState() => _PaperNotesState();
}

class _PaperNotesState extends ConsumerState<PaperNotes> {
  bool _previewNoteMarkdown = false;

  Future<void> _polish(Paper paper) async {
    final text = await polishNote(context, ref, paper.note);
    if (!mounted || text == null) return;
    if (ref.read(paperProvider(paper.id))?.note != paper.note) {
      showMessage('笔记已有新修改，没有替换正文');
      return;
    }
    final library = ref.read(libraryProvider.notifier);
    library.editPaper(paper.id, (p) => p.copyWith(note: text));
    showMessage(
      '已采用润色建议，点此撤销',
      onTap: () {
        library.editPaper(
          paper.id,
          (p) => p.note == text ? p.copyWith(note: paper.note) : p,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = widget.paper;
    final highlights = ref.watch(highlightsProvider(paper.id));
    final linked = ref.watch(linkedMemosProvider(paper.id));
    final qaRecords = ref.watch(paperQaProvider(paper.id));
    final history = ref.watch(historyForPaperProvider(paper.id));
    final knownPapers = ref.watch(libraryProvider.select((s) => s.papers));
    final nasReady = ref.watch(
      settingsProvider.select((s) => s.nasEnabled && s.hasNasEndpoint),
    );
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
            visible:
                paper.note.isNotEmpty ||
                highlights.isNotEmpty ||
                qaRecords.isNotEmpty,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                if (paper.note.trim().isNotEmpty)
                  TextAction(
                    'AI 润色',
                    onPressed: () => unawaited(_polish(paper)),
                  ),
                if (paper.note.trim().isNotEmpty)
                  TextAction(
                    _previewNoteMarkdown ? '编辑笔记' : '排版预览',
                    onPressed: () => setState(
                      () => _previewNoteMarkdown = !_previewNoteMarkdown,
                    ),
                  ),
                TextAction(
                  '复制',
                  onPressed: () => unawaited(
                    copyText(
                      notesMarkdown(paper, highlights, qaRecords),
                      message: '笔记、批注与问答已复制为 Markdown',
                    ),
                  ),
                ),
              ],
            ),
          ),
          child: _previewNoteMarkdown && paper.note.trim().isNotEmpty
              ? Block(
                  radius: ReadingLayout.cardRadius,
                  padding: const EdgeInsets.all(16),
                  child: AcademicMarkdown(
                    data: paper.note,
                    knownPapers: knownPapers,
                  ),
                )
              : NoteField(key: ValueKey(paper.id), paper: paper),
        ),
        Stretch(
          key: const ValueKey('linked'),
          title: linked.isEmpty ? '关联随记' : '关联随记 · ${linked.length}',
          trailing: TextAction(
            '引用到笔记',
            onPressed: () =>
                unawaited(addToMemo(context, ref, [MemoSource.paper(paper)])),
          ),
          child: MotionColumn(
            gap: 8,
            children: [
              for (final memo in linked)
                Block(
                  key: ValueKey(memo.id),
                  onPressed: () => openMemo(context, memo),
                  child: Row(
                    spacing: 10,
                    children: [
                      GlyphIcon(
                        PaperGlyphs.note,
                        size: 17,
                        color: context.colorScheme.primary,
                      ),
                      Expanded(
                        child: ChangingText(
                          memo.displayTitle,
                          maxLines: 2,
                          style: AppTextStyle.subheadline.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                      ),
                      const GlyphIcon(AppGlyphs.chevronForward, size: 15),
                    ],
                  ),
                ),
            ],
          ),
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
        Stretch(
          key: const ValueKey('qa-records'),
          title: qaRecords.isEmpty ? '问答记录' : '问答记录 ${qaRecords.length} 条',
          trailing: TextAction(
            '提问',
            onPressed: () => _openQaSheet(context, paper),
          ),
          child: SpringSwap(
            child: qaRecords.isEmpty
                ? const EmptyNote(
                    key: ValueKey('qa-none'),
                    glyph: PaperGlyphs.chat,
                    text: '向本文提过的问题与原文依据会持久归档并多端同步',
                  )
                : MotionColumn(
                    key: const ValueKey('qa-some'),
                    gap: 8,
                    children: [
                      for (final qa in qaRecords.reversed)
                        _QaRecordTile(key: ValueKey(qa.id), record: qa),
                    ],
                  ),
          ),
        ),
        if (history.isNotEmpty || nasReady)
          Stretch(
            key: const ValueKey('paper-history'),
            title: history.isEmpty ? '变更历史' : '变更历史 ${history.length} 条',
            trailing: nasReady
                ? TextAction(
                    '同步历史',
                    onPressed: () => unawaited(
                      ref
                          .read(nasSyncProvider.notifier)
                          .refreshPaperHistory(paper.id),
                    ),
                  )
                : null,
            child: SpringSwap(
              child: history.isEmpty
                  ? const EmptyNote(
                      key: ValueKey('hist-none'),
                      glyph: AppGlyphs.clock,
                      text: '点“同步历史”拉取该文献在 NAS 上的完整流转记录',
                    )
                  : Block(
                      key: const ValueKey('hist-some'),
                      radius: ReadingLayout.cardRadius,
                      padding: ReadingLayout.row,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 10,
                        children: [
                          for (final item in history.take(12))
                            _HistoryRow(entry: item),
                        ],
                      ),
                    ),
            ),
          ),
      ],
    );
  }

  static void _openQaSheet(BuildContext context, Paper paper) {
    unawaited(
      showSheet<void>(
        context: context,
        builder: (_) => Scaffold(
          title: '问答 · ${paper.shortName}',
          body: Builder(
            builder: (inner) => Padding(
              padding: EdgeInsets.only(top: inner.contentTopPadding),
              child: ReaderChat(paper: paper),
            ),
          ),
        ),
      ),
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
        label: '引用到笔记',
        glyph: AppGlyphs.compose,
        onPressed: () => addToMemo(context, ref, [
          MemoSource.highlight(
            highlight,
            ref.read(paperProvider(highlight.paperId)),
          ),
        ]),
      ),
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
      if (highlight.quote.isNotEmpty)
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
        radius: ReadingLayout.cardRadius,
        padding: ReadingLayout.row,
        onPressed: () => readPaper(
          context,
          ref,
          highlight.paperId,
          passage: highlight.passage,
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
                          highlight.displayText,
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

class _QaRecordTile extends ConsumerWidget {
  const _QaRecordTile({super.key, required this.record});

  final PaperQaRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final paper = ref.watch(paperProvider(record.paperId));
    final knownPapers = ref.watch(libraryProvider.select((s) => s.papers));
    final citations = <int, AcademicCitation>{
      for (final (idx, p) in record.passages.indexed)
        idx + 1: AcademicCitation(index: idx + 1, passage: p, paper: paper),
    };
    final citedSet = extractCitedIndices(
      record.answer,
      maxIndex: record.passages.length,
    );
    List<PopupMenuItem> menu() => [
      PopupMenuItem(
        label: '复制问答',
        glyph: AppGlyphs.copy,
        onPressed: () =>
            unawaited(copyText('Q: ${record.question}\n\nA: ${record.answer}')),
      ),
      PopupMenuItem(
        label: '删除',
        glyph: AppGlyphs.delete,
        danger: true,
        onPressed: () => ref
            .read(chatProvider(record.paperId).notifier)
            .removeTurn(record.id),
      ),
    ];

    return ContextMenuRegion(
      menuBuilder: (_) => menu(),
      child: Block(
        radius: ReadingLayout.cardRadius,
        padding: ReadingLayout.card,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    record.question,
                    style: AppTextStyle.subheadline.of(
                      context,
                      emphasized: true,
                    ),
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
            AcademicMarkdown(
              data: record.answer,
              onExcerpt: (excerpt) => addAnswerToMemo(
                context,
                ref,
                excerpt,
                question: record.question,
                paper: paper,
              ),
              citations: citations,
              knownPapers: knownPapers,
              namesPaperInBadge: false,
              baseStyle: AppTextStyle.footnote
                  .of(context)
                  .copyWith(height: 1.5),
            ),
            for (final (idx, passage) in record.passages.indexed)
              PassageTile(
                passage: passage,
                note: citedSet.contains(idx + 1)
                    ? '✓ 已引用 [${idx + 1}]'
                    : '参考依据 [${idx + 1}]',
                namesPaper: false,
                level: SurfaceLevel.page,
              ),
            Text(
              [
                if (record.actor.isNotEmpty) record.actor,
                relativeTime(record.createdAt),
              ].join(' · '),
              style: AppTextStyle.caption1
                  .of(context)
                  .toTabular
                  .copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.entry});

  final PaperHistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 10,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: GlyphIcon(
            switch (entry.entityType) {
              'qa' => PaperGlyphs.chat,
              'highlight' => PaperGlyphs.highlighter,
              'knowledge' => AppGlyphs.sparkle,
              _ => AppGlyphs.clock,
            },
            size: 15,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(entry.summary, style: AppTextStyle.footnote.of(context)),
              Text(
                [
                  if (entry.actor.isNotEmpty) entry.actor,
                  relativeTime(entry.createdAt),
                  if (entry.seq > 0) '#${entry.seq}',
                ].join(' · '),
                style: AppTextStyle.caption1
                    .of(context)
                    .toTabular
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
