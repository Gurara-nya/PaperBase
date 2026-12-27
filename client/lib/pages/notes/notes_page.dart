import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/routes.dart';
import '../../app/theme.dart';
import '../../data/identifiers.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/plate.dart';
import '../library/compare_page.dart';
import '../paper/paper_page.dart';
import 'memo_actions.dart';
import 'source_picker.dart';

enum _Section {
  memos('随记', '条'),
  papers('单篇', '篇'),
  marks('批注', '条'),
  stars('星标', '篇');

  const _Section(this.label, this.unit);
  final String label;
  final String unit;
}

class NotesPage extends ConsumerStatefulWidget {
  const NotesPage({super.key});
  @override
  ConsumerState<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends ConsumerState<NotesPage> {
  var _section = _Section.memos;
  var _query = '';
  String? _collection;
  bool _onlyBookmarks = false;
  bool _choosing = false;
  final _picked = <String>{};

  void _endSelection() {
    _choosing = false;
    _picked.clear();
  }

  void _toggle(String id) => setState(() {
    if (!_picked.add(id)) _picked.remove(id);
  });

  void _new() => newMemo(context, ref);

  Future<void> _fromSource() async {
    final s = await chooseSource(context, initial: SourceKind.highlights);
    if (mounted && s != null) newMemo(context, ref, sources: [s]);
  }

  List<_Entry> _entries(Library library, Notebook book, String? collection) {
    final query =
        (PaperIdentifier.parse(_query)?.searchTerm ??
                RegExp(r'^\[([^\]]+)\]$').firstMatch(_query.trim())?[1] ??
                _query)
            .trim()
            .toLowerCase();
    final terms = query.split(RegExp(r'\s+')).where((s) => s.isNotEmpty);
    bool matches(Iterable<String> fields) {
      if (query.isEmpty) return true;
      final text = fields.join('\n').toLowerCase();
      return terms.every(text.contains);
    }

    bool inside(Paper? p) =>
        collection == null || (p?.collections.contains(collection) ?? false);
    Iterable<String> meta(Paper p) => [
      p.id,
      p.title,
      ...p.authors,
      ...p.tags,
      p.venue,
      p.doi,
      p.arxiv,
      if (p.year != null) '${p.year}',
    ];
    switch (_section) {
      case _Section.memos:
        return [
          for (final m in book.sorted)
            if ((collection == null ||
                    m.sources.any((s) => inside(library.papers[s.paperId]))) &&
                matches([
                  m.title,
                  m.body,
                  for (final s in m.sources) ...[
                    s.paperId,
                    s.title,
                    s.author,
                    s.doi,
                    s.arxiv,
                    s.quote,
                    s.annotation,
                    if (library.papers[s.paperId] case final p?) ...meta(p),
                  ],
                ]))
              _Entry.memo(m),
        ];
      case _Section.papers:
      case _Section.stars:
        final rows =
            [
              for (final p in library.works)
                if (inside(p) &&
                    (_section == _Section.stars
                        ? p.starred
                        : p.note.trim().isNotEmpty) &&
                    matches([...meta(p), p.note, p.summary]))
                  p,
            ]..sort(
              (a, b) =>
                  (b.openedAt ?? b.addedAt).compareTo(a.openedAt ?? a.addedAt),
            );
        return [
          for (final p in rows)
            _Entry.paper(p, starred: _section == _Section.stars),
        ];
      case _Section.marks:
        final marks = [...library.highlights]
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return [
          for (final h in marks)
            if (library.papers[h.paperId] case final p?)
              if ((!_onlyBookmarks || h.isBookmark) &&
                  inside(p) &&
                  matches([...meta(p), h.displayText, h.note]))
                _Entry.mark(p, h),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(notebookProvider);
    final library = ref.watch(libraryProvider);
    final collection = library.collections
        .where((c) => c.id == _collection)
        .firstOrNull;
    final entries = _entries(library, book, collection?.id);
    final filtered =
        _query.trim().isNotEmpty ||
        collection != null ||
        (_section == _Section.marks && _onlyBookmarks);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final margin = context.listInsets.margin;
    final start = ReadingLayout.pageStart(context);
    final scheme = context.colorScheme;
    final style = AppTextStyle.footnote
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    final section = _section;
    final compare = section == _Section.stars && entries.length >= 2;
    final canChoose = section == _Section.stars || section == _Section.marks;
    final chooseAction = IconButtonData(
      glyph: AppGlyphs.selectAll,
      tooltip: _choosing ? '结束多选' : '多选',
      isSelected: _choosing,
      onPressed: () => setState(() {
        if (_choosing) {
          _endSelection();
        } else {
          _choosing = true;
        }
      }),
    );
    return CallbackShortcuts(
      bindings: {
        controlSingleActivator(LogicalKeyboardKey.keyN): _new,
        if (_choosing)
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              setState(_endSelection),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          title: '笔记',
          titleInset: start,
          primaryAction: IconButtonData(
            glyph: AppGlyphs.compose,
            tooltip: '新建笔记',
            onPressed: _new,
          ),
          iconActions: [if (canChoose) chooseAction],
          searchActions: [if (canChoose) chooseAction],
          searchState: AppBarSearchState(
            hintText: '搜索笔记、文献和原句',
            onSearch: (s) => setState(() => _query = s),
          ),
          body: Builder(
            builder: (context) => FloatingStrip(
              height:
                  ReadingLayout.gap +
                  viewSwitcherHeight +
                  50 +
                  (scale - 1) * 18,
              strip: Padding(
                padding: EdgeInsetsDirectional.only(start: start, end: margin),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: ReadingLayout.gap),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: SegmentedControl<_Section>(
                        track: const Plate(
                          radius: null,
                          padding: EdgeInsets.zero,
                          child: SizedBox.expand(),
                        ),
                        segments: [
                          for (final tab in _Section.values) (tab, tab.label),
                        ],
                        value: _section,
                        onChanged: (tab) => setState(() {
                          if (_section != tab) _endSelection();
                          _section = tab;
                        }),
                      ),
                    ),
                    Expanded(
                      child: Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: Row(
                              spacing: 8,
                              children: [
                                Flexible(
                                  child: PopupAnchor(
                                    popupBuilder: (_) => PopupMenu(
                                      items: [
                                        PopupMenuItem(
                                          label: '全部合集',
                                          checked: collection == null,
                                          onPressed: () => setState(
                                            () => _collection = null,
                                          ),
                                        ),
                                        for (final c in library.collections)
                                          PopupMenuItem(
                                            label: c.name,
                                            checked: c == collection,
                                            onPressed: () => setState(
                                              () => _collection = c.id,
                                            ),
                                          ),
                                      ],
                                    ),
                                    targetBuilder: (open) => PressSurface(
                                      fill: Colors.transparent,
                                      shape: AppShape.full,
                                      onPressed: library.collections.isEmpty
                                          ? null
                                          : open,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 6,
                                          horizontal: 4,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          spacing: 6,
                                          children: [
                                            SizedBox.square(
                                              dimension: 16,
                                              child: SpringSwap(
                                                resizes: false,
                                                alignment: Alignment.center,
                                                child: collection != null
                                                    ? CollectionDot(
                                                        key: ValueKey(
                                                          collection.id,
                                                        ),
                                                        color: collection.color,
                                                      )
                                                    : GlyphIcon(
                                                        PaperGlyphs.folder,
                                                        key: const ValueKey(
                                                          'all',
                                                        ),
                                                        size: 16,
                                                        color: scheme
                                                            .onSurfaceVariant,
                                                      ),
                                              ),
                                            ),
                                            Flexible(
                                              child: SwapText(
                                                collection?.name ?? '全部合集',
                                                style: style,
                                              ),
                                            ),
                                            SpringReveal(
                                              axis: Axis.horizontal,
                                              alignment: Alignment.center,
                                              visible: library
                                                  .collections
                                                  .isNotEmpty,
                                              child: GlyphIcon(
                                                AppGlyphs.chevronDown,
                                                size: 13,
                                                color: scheme.onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                RollingText(
                                  '${entries.length} ${section.unit}',
                                  style: style.toTabular,
                                ),
                              ],
                            ),
                          ),
                          SpringReveal(
                            visible:
                                _choosing ||
                                compare ||
                                section == _Section.memos &&
                                    library.highlights.isNotEmpty ||
                                section == _Section.marks &&
                                    (_onlyBookmarks ||
                                        library.highlights.any(
                                          (h) => h.isBookmark,
                                        )),
                            axis: Axis.horizontal,
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextAction(
                              _choosing
                                  ? '全选当前'
                                  : compare
                                  ? '对比文献'
                                  : section == _Section.marks
                                  ? (_onlyBookmarks ? '全部批注' : '只看书签')
                                  : '从批注写',
                              onPressed: _choosing
                                  ? () => setState(
                                      () => _picked.addAll(
                                        entries.map((e) => e.id),
                                      ),
                                    )
                                  : compare
                                  ? () => openComparison(context, [
                                      for (final e in entries) e.paper!.id,
                                    ])
                                  : section == _Section.marks
                                  ? () => setState(
                                      () => _onlyBookmarks = !_onlyBookmarks,
                                    )
                                  : () => unawaited(_fromSource()),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              body: Builder(
                builder: (context) {
                  final padding = EdgeInsets.fromLTRB(
                    start,
                    context.contentTopPadding + ReadingLayout.tight,
                    margin,
                    context.bottomInset +
                        (_choosing ? 88 : ReadingLayout.bottom),
                  );
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      MotionGrid<_Entry>(
                        items: entries,
                        keyOf: (e) => e.key,
                        structure: section,
                        specOf: (width) {
                          final columns = math.max(
                            1,
                            ((width - padding.horizontal + 12) /
                                    (322 + 38 * (scale - 1)))
                                .floor(),
                          );
                          return GridSpec(
                            columns: columns,
                            gap: ReadingLayout.gap,
                            rowGap: ReadingLayout.gap,
                            itemHeight: 62 + 126 * scale,
                            padding: padding,
                          );
                        },
                        builder: (context, e, _) => _NoteCard(
                          entry: e,
                          picked: _choosing ? _picked.contains(e.id) : null,
                          toggle: () => _toggle(e.id),
                        ),
                      ),
                      SpringFade(
                        visible: entries.isEmpty,
                        child: entries.isNotEmpty
                            ? null
                            : SpringSwap(
                                resizes: false,
                                lift: 6,
                                child: !filtered && section == _Section.memos
                                    ? _Welcome(
                                        key: const ValueKey('welcome'),
                                        padding: padding,
                                        write: _new,
                                        library: library,
                                        onMarks: () => setState(
                                          () => _section = _Section.marks,
                                        ),
                                      )
                                    : EmptyState(
                                        key: ValueKey((section, filtered)),
                                        clearsBar: true,
                                        glyph: filtered
                                            ? AppGlyphs.search
                                            : switch (section) {
                                                _Section.stars =>
                                                  AppGlyphs.star,
                                                _Section.marks =>
                                                  PaperGlyphs.highlighter,
                                                _ => PaperGlyphs.note,
                                              },
                                        title: filtered
                                            ? '没有匹配的内容'
                                            : switch (section) {
                                                _Section.papers => '还没有单篇笔记',
                                                _Section.stars => '还没有星标文献',
                                                _Section.marks => '还没有批注',
                                                _Section.memos => '还没有随记',
                                              },
                                        detail: filtered
                                            ? '换个关键词，或查看全部合集'
                                            : switch (section) {
                                                _Section.stars =>
                                                  '在文库或阅读器里点亮星标，方便下次回读和对比。',
                                                _Section.marks =>
                                                  '在 PDF 中选择文字，划线或写批注就能在这里找回来。',
                                                _ => '在文献详情的「笔记」里记录对这篇文章的看法。',
                                              },
                                        action: TonalButton(
                                          label: filtered ? '清除条件' : '去文库',
                                          onPressed: () {
                                            if (!filtered) {
                                              ref
                                                  .read(navProvider.notifier)
                                                  .to(AppTab.library);
                                            } else {
                                              context
                                                  .findAncestorStateOfType<
                                                    ScaffoldState
                                                  >()
                                                  ?.handleExitSearching();
                                              setState(() {
                                                _collection = null;
                                                _onlyBookmarks = false;
                                              });
                                            }
                                          },
                                        ),
                                      ),
                              ),
                      ),
                      Positioned(
                        left: 6,
                        right: 6,
                        bottom: context.bottomInset + 12,
                        child: Center(
                          child: Rise(
                            visible: _choosing,
                            child: _choosing
                                ? _SelectionBar(
                                    ids: _picked.toList(),
                                    marks: section == _Section.marks,
                                    close: () => setState(_endSelection),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectionBar extends ConsumerWidget {
  const _SelectionBar({
    required this.ids,
    required this.marks,
    required this.close,
  });
  final List<String> ids;
  final bool marks;
  final VoidCallback close;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lib = ref.watch(libraryProvider);
    final byId = {
      if (marks)
        for (final h in lib.highlights) h.id: h,
    };
    final sources = <MemoSource>[
      for (final id in ids)
        if (marks) ...[
          if (byId[id] case final h?)
            MemoSource.highlight(h, lib.papers[h.paperId]),
        ] else if (lib.papers[id] case final p?)
          MemoSource.paper(p),
    ];
    final papers = [
      for (final id in sources.map((s) => s.paperId).toSet()) ?lib.papers[id],
    ];
    return Plate(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 3,
          children: [
            RollingText(
              '已选 ${sources.length}',
              style: AppTextStyle.footnote
                  .of(context, emphasized: true)
                  .toTabular,
            ),
            TonalButton(
              label: '写笔记',
              glyph: AppGlyphs.compose,
              onPressed: sources.isEmpty
                  ? null
                  : () => unawaited(addToMemo(context, ref, sources)),
            ),
            if (!marks)
              TonalButton(
                label: '对比',
                onPressed: papers.isEmpty
                    ? null
                    : () => openComparison(context, papers.map((p) => p.id)),
              ),
            PopupAnchor(
              popupBuilder: (_) =>
                  PopupMenu(items: collectionMenuItems(context, ref, papers)),
              targetBuilder: (open) => IconButton(
                tooltip: '加入合集',
                onPressed: papers.isEmpty ? null : open,
                icon: const GlyphIcon(PaperGlyphs.folder, size: 18),
              ),
            ),
            IconButton(
              tooltip: '取消选择',
              onPressed: close,
              icon: const GlyphIcon(AppGlyphs.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

/// No fake entries. Offer a user's recent highlights as starting points.
class _Welcome extends ConsumerWidget {
  const _Welcome({
    super.key,
    required this.padding,
    required this.write,
    required this.library,
    required this.onMarks,
  });
  final EdgeInsets padding;
  final VoidCallback write, onMarks;
  final Library library;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.colorScheme;
    final marks = [
      ...library.highlights.where((h) => library.papers.containsKey(h.paperId)),
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return PageScroll(
      padding: padding,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1024),
          child: MotionColumn(
            gap: ReadingLayout.section,
            children: [
              Block(
                key: const ValueKey('new'),
                padding: ReadingLayout.card,
                onPressed: write,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 10,
                  children: [
                    Row(
                      spacing: 12,
                      children: [
                        GlyphIcon(
                          AppGlyphs.compose,
                          size: 22,
                          color: scheme.primary,
                        ),
                        Expanded(
                          child: Text(
                            '写下阅读时的想法',
                            style: AppTextStyle.headline.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '可以引用多篇文献、划线或具体段落。点引用编号就能回到出处。',
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.5,
                          ),
                    ),
                    const SizedBox(height: 2),
                    FilledButton(onPressed: write, child: const Text('写一条笔记')),
                  ],
                ),
              ),
              if (marks.isNotEmpty)
                Stretch(
                  key: const ValueKey('recent'),
                  title: '最近批注',
                  trailing: TextAction('查看全部', onPressed: onMarks),
                  child: MotionColumn(
                    gap: 8,
                    children: [
                      for (final mark in marks.take(3))
                        Block(
                          key: ValueKey(mark.id),
                          onPressed: () => openMemoSource(
                            context,
                            ref,
                            MemoSource.highlight(
                              mark,
                              library.papers[mark.paperId],
                            ),
                          ),
                          padding: ReadingLayout.row,
                          child: Row(
                            spacing: 12,
                            children: [
                              _Stripe(color: mark.color),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: 6,
                                  children: [
                                    ChangingText(
                                      mark.isBookmark
                                          ? library.papers[mark.paperId]!.title
                                          : mark.displayText.isEmpty
                                          ? mark.note
                                          : mark.displayText,
                                      maxLines: 2,
                                      style: AppTextStyle.subheadline.of(
                                        context,
                                      ),
                                    ),
                                    ChangingText(
                                      mark.isBookmark
                                          ? mark.displayText
                                          : '第 ${mark.page} 页 · ${library.papers[mark.paperId]!.title}',
                                      style: AppTextStyle.caption1
                                          .of(context)
                                          .copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: '引用这条批注',
                                icon: const GlyphIcon(
                                  AppGlyphs.compose,
                                  size: 18,
                                ),
                                onPressed: () => newMemo(
                                  context,
                                  ref,
                                  sources: [
                                    MemoSource.highlight(
                                      mark,
                                      library.papers[mark.paperId],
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
            ],
          ),
        ),
      ),
    );
  }
}

class _Stripe extends StatelessWidget {
  const _Stripe({required this.color});
  final int color;
  @override
  Widget build(BuildContext context) => Container(
    width: 4,
    height: 42,
    decoration: BoxDecoration(
      color: highlightColors[color % highlightColors.length],
      borderRadius: BorderRadius.circular(3),
    ),
  );
}

class _Entry {
  const _Entry.memo(this.memo)
    : paper = null,
      mark = null,
      section = _Section.memos;
  const _Entry.mark(this.paper, this.mark)
    : memo = null,
      section = _Section.marks;
  const _Entry.paper(this.paper, {required bool starred})
    : memo = null,
      mark = null,
      section = starred ? _Section.stars : _Section.papers;
  final _Section section;
  final Paper? paper;
  final Highlight? mark;
  final Memo? memo;
  String get id => memo?.id ?? mark?.id ?? paper!.id;
  Object get key => (section, id);
}

class _NoteCard extends ConsumerWidget {
  const _NoteCard({
    required this.entry,
    required this.picked,
    required this.toggle,
  });
  final _Entry entry;
  final bool? picked;
  final VoidCallback toggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.colorScheme;
    final m = entry.memo;
    final p = entry.paper;
    final h = entry.mark;
    final isStar = entry.section == _Section.stars;
    final caption = AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    final first = m?.sources.firstOrNull;
    final heading = m?.displayTitle ?? p!.title;
    final text = m != null
        ? m.excerpt
        : h != null
        ? [h.note, h.displayText].where((s) => s.isNotEmpty).join(' · ')
        : p!.note.trim().isNotEmpty
        ? p.note.trim()
        : p.summary.isNotEmpty
        ? p.summary
        : p.authorLine;
    final footer = m != null
        ? first == null
              ? '未关联文献'
              : '${m.sources.length} 条引用 · ${first.title}'
        : h != null
        ? '第 ${h.page} 页 · ${p!.shortName}'
        : [p!.shortName, if (p.venue.isNotEmpty) p.venue].join(' · ');
    final meta = m != null
        ? relativeTime(m.updatedAt.toLocal())
        : h != null
        ? relativeTime(h.createdAt.toLocal())
        : isStar
        ? p!.reading.label
        : '单篇笔记';
    void open() {
      if (picked != null) {
        toggle();
        return;
      }
      if (m != null) {
        openMemo(context, m);
        return;
      }
      if (h != null) {
        openMemoSource(context, ref, MemoSource.highlight(h, p));
        return;
      }
      if (isStar && p!.hasFile) {
        readPaper(context, ref, p.id);
        return;
      }
      unawaited(
        pushPage<void>(
          context,
          PaperPage(
            paperId: p!.id,
            initialTab: isStar ? PaperTab.info : PaperTab.notes,
          ),
        ),
      );
    }

    List<PopupMenuItem> menu() {
      if (m != null) {
        return [
          PopupMenuItem(
            label: '编辑笔记',
            glyph: AppGlyphs.edit,
            onPressed: () => openMemo(context, m, editing: true),
          ),
          ...memoMenu(context, ref, m),
        ];
      }
      if (h != null) {
        return [
          PopupMenuItem(
            label: '引用到笔记',
            glyph: AppGlyphs.compose,
            onPressed: () =>
                addToMemo(context, ref, [MemoSource.highlight(h, p)]),
          ),
          PopupMenuItem(
            label: '查看本篇批注',
            glyph: PaperGlyphs.highlighter,
            onPressed: () => pushPage<void>(
              context,
              PaperPage(paperId: p!.id, initialTab: PaperTab.notes),
            ),
          ),
          PopupMenuItem(
            label: h.isBookmark ? '移除书签' : '删除批注',
            danger: true,
            glyph: AppGlyphs.delete,
            onPressed: () => removeHighlight(ref, h),
          ),
        ];
      }
      return paperMenuItems(context, ref, [p!]);
    }

    return MenuRegion(
      menuBuilder: (_) => menu(),
      child: Block(
        onPressed: open,
        padding: ReadingLayout.row,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 40,
              child: Row(
                spacing: 8,
                children: [
                  if (h?.isBookmark == true)
                    GlyphIcon(
                      PaperGlyphs.bookmark,
                      size: 16,
                      fill: 1,
                      color: scheme.primary,
                    )
                  else if (h != null)
                    SizedBox.square(
                      dimension: 12,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color:
                              highlightColors[h.color % highlightColors.length],
                        ),
                      ),
                    )
                  else if (isStar)
                    const StarGlyph(starred: true, size: 17)
                  else
                    GlyphIcon(
                      m?.pinned == true ? AppGlyphs.pin : PaperGlyphs.note,
                      size: 17,
                      color: scheme.primary,
                    ),
                  Expanded(
                    child: ChangingText(
                      m?.pinned == true ? '置顶 · $meta' : meta,
                      style: caption,
                    ),
                  ),
                  if (h != null)
                    SpringReveal(
                      visible: picked == null,
                      axis: Axis.horizontal,
                      child: IconButton(
                        tooltip: '引用到笔记',
                        icon: const GlyphIcon(AppGlyphs.compose, size: 17),
                        onPressed: () => unawaited(
                          addToMemo(context, ref, [MemoSource.highlight(h, p)]),
                        ),
                      ),
                    ),
                  SizedBox.square(
                    dimension: 40,
                    child: SpringSwap(
                      alignment: Alignment.center,
                      resizes: false,
                      child: picked == null
                          ? PopupAnchor(
                              key: const ValueKey('options'),
                              targetBuilder: (open) => IconButton(
                                tooltip: '更多',
                                onPressed: open,
                                icon: const GlyphIcon(AppGlyphs.more, size: 18),
                              ),
                              popupBuilder: (_) =>
                                  PopupMenu(items: menu(), maxVisibleItems: 12),
                            )
                          : IconButton(
                              key: const ValueKey('select'),
                              tooltip: picked! ? '取消选中' : '选中',
                              onPressed: toggle,
                              icon: SpringBuilder(
                                value: picked! ? 1 : 0,
                                spring: Springs.lively,
                                builder: (context, t, _) => GlyphIcon(
                                  AppGlyphs.checkCircle,
                                  size: 20 + 2 * t,
                                  fill: t.clamp(0, 1),
                                  color: Color.lerp(
                                    scheme.onSurfaceVariant.opacity60,
                                    scheme.primary,
                                    t.clamp(0, 1),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
            ChangingText(
              heading,
              maxLines: 2,
              style: AppTextStyle.headline.of(context, emphasized: true),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: ChangingText(
                  text,
                  maxLines: 2,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
            const SizedBox(height: 5),
            Row(
              spacing: 6,
              children: [
                GlyphIcon(
                  m != null ? AppGlyphs.link : PaperGlyphs.openBook,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                Expanded(child: ChangingText(footer, style: caption)),
                GlyphIcon(
                  AppGlyphs.chevronForward,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
