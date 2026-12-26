import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/messages.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/chip_strip.dart';
import '../../widgets/count_chip.dart';
import '../../widgets/paper_actions.dart';
import 'compare_page.dart';

/// Views and collections as one row of chips on a plate under the app bar.
class LibraryStrip extends ConsumerWidget {
  const LibraryStrip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(filterProvider);
    final collections = ref.watch(
      libraryProvider.select((lib) => lib.collections),
    );
    final works = ref.watch(matchingPapersProvider);
    final collectionCounts = <String, int>{};
    for (final paper in works.where(filter.view.holds)) {
      for (final id in paper.collections) {
        collectionCounts[id] = (collectionCounts[id] ?? 0) + 1;
      }
    }
    final inCollection = filter.collection == null
        ? works
        : works
              .where((p) => p.collections.contains(filter.collection))
              .toList();
    void change(LibraryFilter Function(LibraryFilter) edit) =>
        ref.read(filterProvider.notifier).change(edit);
    final label = _filterLabel(filter);
    return ChipStrip(
      leading: SpringReveal(
        visible: filter.extra > 0,
        axis: Axis.horizontal,
        alignment: AlignmentDirectional.centerStart,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: SpringSwap(
            axis: Axis.horizontal,
            alignment: AlignmentDirectional.centerStart,
            child: Tooltip(
              key: ValueKey(label),
              message: '清除筛选 · $label',
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 144),
                child: Chip(
                  label: label,
                  onDeleted: () => change((filter) => filter.withoutExtras),
                ),
              ),
            ),
          ),
        ),
      ),
      children: [
        for (final view in SmartView.values)
          CountChip(
            isBare: true,
            label: view.label,
            count: view == SmartView.all
                ? works.length
                : inCollection.where(view.holds).length,
            // "All" is everything there is, so it is off while a
            // collection is picked, and pressing it lets go of that.
            selected:
                filter.view == view &&
                (view != SmartView.all || filter.collection == null),
            onPressed: () => change(
              (state) => view == SmartView.all
                  ? state.copyWith(view: view, collection: () => null)
                  : state.copyWith(
                      view: state.view == view ? SmartView.all : view,
                    ),
            ),
          ),
        const ChipStripDivider(),
        MotionWrap(
          spacing: 4,
          children: [
            for (final entry in collections)
              _CollectionChip(
                key: ValueKey(entry.id),
                collection: entry,
                count: collectionCounts[entry.id] ?? 0,
                selected: filter.collection == entry.id,
                onPressed: () => change(
                  (state) => state.copyWith(
                    collection: () =>
                        state.collection == entry.id ? null : entry.id,
                  ),
                ),
              ),
            // What a finger is given to hit is higher than the strip
            // and would push the chips beside it down.
            SizedBox(
              key: const ValueKey('+'),
              height: ChipStrip.inner,
              child: IconButton(
                tooltip: '新建合集',
                onPressed: () => unawaited(newCollection(context, ref)),
                icon: const GlyphIcon(AppGlyphs.add, size: 18),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

String _filterLabel(LibraryFilter filter) {
  if (filter.extra == 1) {
    if (filter.pdf != PdfFilter.any) return filter.pdf.label;
    if (filter.withHighlights) return '有批注';
    if (filter.withNotes) return '有笔记';
    if (filter.kinds.isNotEmpty) return filter.kinds.single.label;
    if (filter.tags.isNotEmpty) return filter.tags.single;
    return '年份';
  }
  return '${filter.extra} 项筛选';
}

class _CollectionChip extends ConsumerWidget {
  const _CollectionChip({
    super.key,
    required this.collection,
    required this.count,
    required this.selected,
    required this.onPressed,
  });

  final Collection collection;
  final int count;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(libraryProvider.notifier);
    return ContextMenuRegion(
      menuBuilder: (context) => [
        if (count >= 2)
          PopupMenuItem(
            label: '对比合集中的文献',
            glyph: PaperGlyphs.balance,
            onPressed: () => openComparison(
              context,
              ref
                  .read(matchingPapersProvider)
                  .where(ref.read(filterProvider).view.holds)
                  .where((p) => p.collections.contains(collection.id))
                  .map((p) => p.id),
            ),
          ),
        PopupMenuItem(
          label: '重命名…',
          glyph: AppGlyphs.edit,
          onPressed: () async {
            final name = await askText(
              context,
              title: '重命名合集',
              label: '名称',
              value: collection.name,
            );
            if (name != null) {
              notifier.editCollection(
                collection.id,
                (entry) => entry.copyWith(name: name.trim()),
              );
            }
          },
        ),
        PopupMenuItem(
          label: '颜色',
          glyph: AppGlyphs.palette,
          subItems: [
            for (final (index, name) in const [
              '红',
              '蓝',
              '紫',
              '粉',
              '橙',
              '绿',
              '黄',
              '灰',
            ].indexed)
              if (index < seedColors.length)
                PopupMenuItem(
                  label: name,
                  checked: collection.color == index,
                  onPressed: () => notifier.editCollection(
                    collection.id,
                    (entry) => entry.copyWith(color: index),
                  ),
                ),
          ],
        ),
        PopupMenuItem(
          label: '删除合集',
          subtitle: '里面的论文留在库中',
          glyph: AppGlyphs.delete,
          danger: true,
          onPressed: () => removeCollection(ref, collection),
        ),
      ],
      child: CountChip(
        isBare: true,
        label: collection.name,
        count: count,
        color: collection.color,
        selected: selected,
        onPressed: onPressed,
      ),
    );
  }
}
