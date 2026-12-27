import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../app/routes.dart';
import '../../data/answer_excerpt.dart';
import '../../data/importer.dart' show newId;
import '../../data/memo_tools.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/open.dart';
import 'memo_page.dart';

void openMemo(BuildContext context, Memo memo, {bool editing = false}) {
  unawaited(pushPage<void>(context, MemoPage(memo: memo, editing: editing)));
}

void newMemo(
  BuildContext context,
  WidgetRef ref, {
  Iterable<MemoSource> sources = const [],
  String title = '',
}) {
  var memo = Memo.empty(newId('memo')).copyWith(title: title);
  if (sources.isNotEmpty) {
    memo = insertSources(
      memo,
      sources,
      const TextSelection.collapsed(offset: 0),
    ).$1;
    ref.read(notebookProvider.notifier).put(memo);
  }
  openMemo(context, memo, editing: true);
}

void openMemoSource(BuildContext context, WidgetRef ref, MemoSource source) {
  final paper = ref.read(paperProvider(source.paperId));
  if (paper == null) {
    showMessage('原文献已移出文库，笔记保留了引用内容');
  } else if (source.page == null || !paper.hasFile) {
    showPaper(context, ref, source.paperId);
  } else if (source.quote.trim().isEmpty) {
    readPaper(context, ref, source.paperId, page: source.page);
  } else {
    readPaper(context, ref, source.paperId, passage: source.passage);
  }
}

Future<void> addToMemo(
  BuildContext context,
  WidgetRef ref,
  List<MemoSource> sources,
) async {
  if (sources.isEmpty) return;
  final notes = ref.read(notebookProvider).sorted;
  if (notes.isEmpty) {
    newMemo(context, ref, sources: sources);
    return;
  }
  final selected = await showSheet<String>(
    context: context,
    props: const SheetProps(sideMaxWidth: 460, detents: [0.82]),
    builder: (_) => _DestinationSheet(notes: notes),
  );
  if (selected == null || !context.mounted || !ref.context.mounted) return;
  if (selected.isEmpty) {
    newMemo(context, ref, sources: sources);
    return;
  }
  final memo = ref.read(memoProvider(selected));
  if (memo == null) {
    showMessage('这条笔记已被移除', level: BannerLevel.warning);
    return;
  }
  final additions = sources
      .where((s) => !memo.sources.any((old) => old.sameLocation(s)))
      .toList();
  if (additions.isEmpty) {
    openMemo(context, memo);
    return;
  }
  final body = memo.body;
  final text = body.isEmpty ? '' : '$body\n\n';
  final next = insertSources(
    memo.copyWith(body: text),
    additions,
    TextSelection.collapsed(offset: text.length),
  ).$1;
  ref.read(notebookProvider.notifier).put(next);
  showMessage(
    '已加入「${memo.displayTitle}」，点此继续写',
    level: BannerLevel.success,
    onTap: () {
      if (context.mounted && ref.context.mounted) {
        final saved = ref.read(memoProvider(selected));
        if (saved != null) openMemo(context, saved, editing: true);
      }
    },
  );
}

/// Keep the selection independent of the rest of the streaming answer and
/// resolve the destination again after the sheet closes (sync can edit it).
Future<void> addAnswerToMemo(
  BuildContext context,
  WidgetRef ref,
  AnswerExcerpt excerpt, {
  required String question,
  Paper? paper,
}) async {
  if (excerpt.isEmpty) return;
  final withContext = excerpt.sources.isEmpty && paper != null
      ? AnswerExcerpt([
          ...excerpt.runs,
          if (excerpt.runs.last.text.endsWith('\n```'))
            const ExcerptRun.text('\n\n'),
          ExcerptRun.reference(MemoSource.paper(paper)),
        ])
      : excerpt;
  final notes = ref.read(notebookProvider).sorted;
  final chosen = await showSheet<String>(
    context: context,
    props: SheetProps(
      sideMaxWidth: 460,
      detents: notes.isEmpty ? const [0.60, 1.0] : const [0.84, 1.0],
    ),
    builder: (_) => _DestinationSheet(notes: notes, excerpt: withContext),
  );
  if (chosen == null || !context.mounted || !ref.context.mounted) return;
  final current = chosen.isEmpty
      ? Memo.empty(newId('memo')).copyWith(
          title: question
              .trim()
              .replaceAll(RegExp(r'\s+'), ' ')
              .characters
              .take(54)
              .toString(),
        )
      : ref.read(memoProvider(chosen));
  if (current == null) {
    showMessage('这条笔记已被移除，未写入摘录', level: BannerLevel.warning);
    return;
  }
  final updated = withContext.appendTo(current);
  ref.read(notebookProvider.notifier).put(updated);
  if (chosen.isEmpty) {
    openMemo(context, updated);
  } else {
    showMessage(
      '已加入「${current.displayTitle}」，点此查看',
      level: BannerLevel.success,
      onTap: () {
        if (!context.mounted || !ref.context.mounted) return;
        final live = ref.read(memoProvider(chosen));
        if (live != null) openMemo(context, live);
      },
    );
  }
}

Future<void> deleteMemo(
  BuildContext context,
  WidgetRef ref,
  Memo memo, {
  bool close = false,
}) async {
  final approved = await confirm(
    context,
    title: '删除这条笔记？',
    message: '原文献、划线和批注都会保留。',
    action: '删除',
    destructive: true,
  );
  if (!approved || !context.mounted || !ref.context.mounted) return;
  final current = ref.read(memoProvider(memo.id));
  if (current == null) return;
  final book = ref.read(notebookProvider.notifier);
  book.remove(memo.id);
  if (close) Navigator.of(context).pop();
  showMessage('已删除笔记，点这里撤销', onTap: () => book.put(current, touch: false));
}

List<PopupMenuItem> memoMenu(
  BuildContext context,
  WidgetRef ref,
  Memo memo, {
  bool close = false,
}) => [
  if (!close)
    PopupMenuItem(
      label: memo.pinned ? '取消置顶' : '置顶笔记',
      glyph: AppGlyphs.pin,
      onPressed: () {
        final latest = ref.read(memoProvider(memo.id));
        if (latest != null) {
          ref
              .read(notebookProvider.notifier)
              .put(latest.copyWith(pinned: !latest.pinned), touch: false);
        }
      },
    ),
  PopupMenuItem(
    label: '复制 Markdown',
    glyph: AppGlyphs.copy,
    onPressed: memo.isEmpty
        ? null
        : () => copyText(memoMarkdown(memo), message: '已复制笔记和引用来源'),
  ),
  PopupMenuItem(
    label: '删除笔记',
    glyph: AppGlyphs.delete,
    danger: true,
    onPressed: ref.read(memoProvider(memo.id)) == null
        ? null
        : () => deleteMemo(context, ref, memo, close: close),
  ),
];

class _DestinationSheet extends StatefulWidget {
  const _DestinationSheet({required this.notes, this.excerpt});
  final List<Memo> notes;
  final AnswerExcerpt? excerpt;
  @override
  State<_DestinationSheet> createState() => _DestinationSheetState();
}

class _DestinationSheetState extends State<_DestinationSheet> {
  String _query = '';
  late final _scroll = sheetScrollController(context);
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final matches = widget.notes
        .where(
          (m) =>
              _query.isEmpty ||
              '${m.displayTitle}\n${m.body}'.toLowerCase().contains(_query),
        )
        .toList();
    final scheme = context.colorScheme;
    final clip = widget.excerpt;
    final hasNotes = widget.notes.isNotEmpty;
    return Scaffold(
      title: clip == null ? '加入笔记' : '添加到笔记',
      body: Builder(
        builder: (context) => CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverPadding(
              padding: context.listInsets.page(
                top: context.contentTopPadding + ReadingLayout.tight,
              ),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: ReadingLayout.gap,
                  children: [
                    if (clip != null) _ClipPreview(clip: clip),
                    FilledButton.icon(
                      onPressed: () => Navigator.of(context).pop(''),
                      icon: const GlyphIcon(AppGlyphs.compose, size: 18),
                      label: const Text('新建笔记'),
                    ),
                    if (widget.notes.length > 4)
                      SearchField(
                        hintText: '查找已有笔记',
                        fill: SurfaceLevel.card.colorOf(scheme),
                        onChanged: (s) =>
                            setState(() => _query = s.trim().toLowerCase()),
                      ),
                    if (hasNotes)
                      Text('追加到已有笔记', style: context.cardHeaderStyle),
                    if (hasNotes && matches.isEmpty)
                      Text(
                        '没有匹配的笔记',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: context.listInsets.page(
                top: ReadingLayout.small,
                bottom: context.bottomInset + ReadingLayout.bottom,
              ),
              sliver: SliverList.separated(
                itemCount: matches.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: ReadingLayout.small),
                itemBuilder: (_, i) {
                  final m = matches[i];
                  return Block(
                    padding: ReadingLayout.row,
                    onPressed: () => Navigator.of(context).pop(m.id),
                    child: Row(
                      spacing: ReadingLayout.gap,
                      children: [
                        GlyphIcon(
                          m.pinned ? AppGlyphs.pin : PaperGlyphs.note,
                          size: 18,
                          color: scheme.primary,
                        ),
                        Expanded(
                          child: Text(
                            m.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.subheadline.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                        GlyphIcon(
                          AppGlyphs.addCircle,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClipPreview extends StatefulWidget {
  const _ClipPreview({required this.clip});
  final AnswerExcerpt clip;
  @override
  State<_ClipPreview> createState() => _ClipPreviewState();
}

class _ClipPreviewState extends State<_ClipPreview> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final sources = widget.clip.sources;
    final passages = sources
        .where((s) => s.page != null && s.quote.isNotEmpty)
        .length;
    final docs = sources.map((s) => s.paperId).toSet().length;
    final muted = AppTextStyle.footnote
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    final text = widget.clip.runs.map((r) => r.text).join().trim();
    return Block(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: ReadingLayout.gap,
        children: [
          Row(
            spacing: ReadingLayout.small,
            children: [
              GlyphIcon(AppGlyphs.sparkle, size: 17, color: scheme.primary),
              Expanded(
                child: Text(
                  'AI 回答摘录',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: scheme.primary),
                ),
              ),
              if (sources.isEmpty) Text('仅文字', style: muted),
            ],
          ),
          if (text.isNotEmpty)
            FoldText(
              text,
              lines: 3,
              style: AppTextStyle.callout.of(context).copyWith(height: 1.46),
            ),
          if (sources.isNotEmpty) ...[
            PressSurface(
              onPressed: () => setState(() => _expanded = !_expanded),
              shape: AppShape.all(ReadingLayout.insetRadius),
              fill: SurfaceLevel.inset.colorOf(scheme),
              childFills: true,
              child: Padding(
                padding: ReadingLayout.inset,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      spacing: ReadingLayout.small,
                      children: [
                        GlyphIcon(
                          PaperGlyphs.quote,
                          size: 16,
                          color: scheme.primary,
                        ),
                        Expanded(
                          child: Text(
                            [
                              '$docs 篇文献',
                              if (passages > 0) '$passages 段原文',
                            ].join(' · '),
                            style: AppTextStyle.footnote.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                        SpringBuilder(
                          value: _expanded ? 1 : 0,
                          spring: Springs.size,
                          builder: (_, v, child) => Transform.rotate(
                            angle: v * 3.14159265,
                            child: child,
                          ),
                          child: GlyphIcon(
                            AppGlyphs.chevronDown,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    SpringReveal(
                      visible: _expanded,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final s in sources)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: ReadingLayout.gap,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: ReadingLayout.tight,
                                children: [
                                  Text(
                                    [
                                      if (s.page != null) '第 ${s.page} 页',
                                      s.title,
                                    ].join(' · '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.footnote.of(
                                      context,
                                      emphasized: true,
                                    ),
                                  ),
                                  if (s.quote.trim().isNotEmpty)
                                    Text(
                                      s.quote,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: muted,
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
