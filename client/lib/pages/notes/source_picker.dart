import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../data/identifiers.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import '../../widgets/empty.dart';
import '../../widgets/marks.dart';

enum SourceKind {
  papers('文献'),
  starred('星标'),
  highlights('批注'),
  passages('原句');

  const SourceKind(this.label);
  final String label;
}

Future<MemoSource?> chooseSource(
  BuildContext context, {
  SourceKind initial = SourceKind.papers,
  Set<String>? excludePapers,
}) => showSheet<MemoSource>(
  context: context,
  props: const SheetProps(sideMaxWidth: 520, detents: [0.92]),
  builder: (_) => _SourcePicker(initial: initial, excludePapers: excludePapers),
);

/// Filter inside this sheet only. Picking a source never changes the user's
/// library search, selection, or collection.
class _SourcePicker extends ConsumerStatefulWidget {
  const _SourcePicker({required this.initial, required this.excludePapers});
  final SourceKind initial;
  final Set<String>? excludePapers;

  @override
  ConsumerState<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends ConsumerState<_SourcePicker> {
  late SourceKind _kind = widget.initial;
  String? _collection;
  String _query = '';
  late final ScrollController _scroll;
  @override
  void initState() {
    super.initState();
    _scroll = sheetScrollController(context);
  }

  bool get _papersOnly => widget.excludePapers != null;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _change(VoidCallback edit) {
    setState(edit);
    if (_scroll.hasClients) {
      if (context.disableAnimations) {
        _scroll.jumpTo(0);
      } else {
        _scroll.animateTo(0, duration: commonDuration, curve: Easing.standard);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(libraryProvider);
    final collection = library.collections
        .where((c) => c.id == _collection)
        .firstOrNull;
    final query =
        (PaperIdentifier.parse(_query)?.searchTerm ??
                RegExp(r'^\[([^\]]+)\]$').firstMatch(_query.trim())?[1] ??
                _query)
            .toLowerCase();
    final terms = query
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final papers = <String, Paper>{
      for (final paper in library.works)
        if (!(widget.excludePapers?.contains(paper.id) ?? false) &&
            (collection == null || paper.collections.contains(collection.id)))
          paper.id: paper,
    };
    final fields = <String, String>{};
    bool matches(Paper p, [String text = '']) {
      if (terms.isEmpty) return true;
      final meta = fields[p.id] ??= [
        p.id,
        p.title,
        ...p.authors,
        p.doi,
        p.arxiv,
        p.venue,
        ...p.tags,
        if (p.year != null) '${p.year}',
      ].join('\n').toLowerCase();
      final more = text.toLowerCase();
      return terms.every((word) => meta.contains(word) || more.contains(word));
    }

    final choices = <_Choice>[];
    switch (_kind) {
      case SourceKind.starred:
      case SourceKind.papers:
        final ordered =
            papers.values
                .where(
                  (p) =>
                      (_kind != SourceKind.starred || p.starred) && matches(p),
                )
                .toList()
              ..sort(
                (a, b) => (b.openedAt ?? b.addedAt).compareTo(
                  a.openedAt ?? a.addedAt,
                ),
              );
        for (final paper in ordered) {
          choices.add(_Choice(paper: paper));
        }
      case SourceKind.highlights:
        final marks = [...library.highlights]
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        for (final h in marks) {
          final p = papers[h.paperId];
          if (p != null && matches(p, '${h.note}\n${h.displayText}')) {
            choices.add(_Choice(paper: p, highlight: h));
          }
        }
      case SourceKind.passages:
        for (final item in ref.watch(knowledgeProvider).items) {
          final p = papers[item.passage.paperId];
          if (p != null &&
              item.passage.quote.trim().isNotEmpty &&
              matches(p, '${item.text}\n${item.passage.quote}')) {
            choices.add(_Choice(paper: p, item: item));
          }
        }
    }
    final scheme = context.colorScheme;
    return Scaffold(
      title: _papersOnly ? '添加对比文献' : '插入引用',
      iconActions: [
        if (library.collections.isNotEmpty)
          IconButtonData(
            glyph: PaperGlyphs.folder,
            tooltip: '按合集查找',
            isSelected: collection != null,
            onPressed: null,
            menuItems: () => [
              PopupMenuItem(
                label: '全部合集',
                checked: collection == null,
                onPressed: () => _change(() => _collection = null),
              ),
              for (final c in library.collections)
                PopupMenuItem(
                  label: c.name,
                  checked: c == collection,
                  onPressed: () => _change(() => _collection = c.id),
                ),
            ],
          ),
      ],
      body: Builder(
        builder: (context) {
          final side = context.listInsets.margin;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              context.contentTopPadding,
              side,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SearchField(
                  fill: SurfaceLevel.card.colorOf(scheme),
                  hintText: _papersOnly ? '搜索标题、作者或编号' : '搜索标题、作者、编号或原句',
                  onChanged: (s) => _change(() => _query = s),
                ),
                const SizedBox(height: 10),
                SegmentedControl<SourceKind>(
                  segments: [
                    for (final kind in SourceKind.values)
                      if (!_papersOnly ||
                          kind == SourceKind.papers ||
                          kind == SourceKind.starred)
                        (kind, kind.label),
                  ],
                  value: _kind,
                  onChanged: (kind) => _change(() => _kind = kind),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  child: ChangingText(
                    '${collection?.name ?? "全部合集"} · ${choices.length} ${_kind == SourceKind.passages || _kind == SourceKind.highlights ? "条" : "篇"}',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
                Expanded(
                  child: choices.isEmpty
                      ? EmptyNote(
                          glyph: AppGlyphs.search,
                          text: _query.isNotEmpty
                              ? '没有找到匹配的内容'
                              : switch (_kind) {
                                  SourceKind.starred => '在文库中点亮星标，论文就会出现在这里',
                                  SourceKind.highlights =>
                                    '在 PDF 中选中文字，划线或写批注后就能在这里引用',
                                  SourceKind.passages => '整理文献后，可以引用知识库里带页码的原句',
                                  SourceKind.papers => '这里没有其他文献',
                                },
                        )
                      : ListView.separated(
                          controller: _scroll,
                          itemCount: choices.length,
                          padding: EdgeInsets.only(
                            bottom: context.bottomInset + 20,
                          ),
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, i) =>
                              _SourceChoice(choice: choices[i]),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Choice {
  const _Choice({required this.paper, this.highlight, this.item});
  final Paper paper;
  final Highlight? highlight;
  final KnowledgeItem? item;

  MemoSource get source {
    if (highlight case final mark?) return MemoSource.highlight(mark, paper);
    if (item case final point?) return MemoSource.passage(point.passage, paper);
    return MemoSource.paper(paper);
  }
}

class _SourceChoice extends StatelessWidget {
  const _SourceChoice({required this.choice});
  final _Choice choice;
  @override
  Widget build(BuildContext context) {
    final s = choice.source;
    final scheme = context.colorScheme;
    return Block(
      radius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onPressed: () => Navigator.of(context).pop(s),
      child: Row(
        spacing: 12,
        children: [
          if (choice.highlight?.isBookmark == true)
            GlyphIcon(
              PaperGlyphs.bookmark,
              size: 18,
              fill: 1,
              color: scheme.primary,
            )
          else if (s.color case final color?)
            Container(
              width: 5,
              height: 42,
              decoration: BoxDecoration(
                color: highlightColors[color % highlightColors.length],
                borderRadius: BorderRadius.circular(4),
              ),
            )
          else if (s.page != null)
            GlyphIcon(PaperGlyphs.quote, size: 18, color: scheme.primary)
          else if (choice.paper.starred)
            const StarGlyph(starred: true, size: 18)
          else
            GlyphIcon(
              PaperGlyphs.library,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(
                  s.quote.isEmpty ? s.title : s.quote,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
                if (s.annotation.isNotEmpty || choice.item != null)
                  Text(
                    s.annotation.isNotEmpty ? s.annotation : choice.item!.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.footnote.of(context),
                  ),
                Text(
                  s.page == null
                      ? s.caption
                      : choice.highlight?.isBookmark == true
                      ? '书签 · 第 ${s.page} 页'
                      : '第 ${s.page} 页 · ${s.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          GlyphIcon(AppGlyphs.addCircle, size: 19, color: scheme.primary),
        ],
      ),
    );
  }
}
