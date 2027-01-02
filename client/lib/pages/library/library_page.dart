import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/import_flow.dart';
import '../../data/identifiers.dart';
import '../../data/importer.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/chip_strip.dart';
import '../../widgets/empty.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/plate.dart';
import '../../widgets/remote_analyze_sheet.dart';
import '../../widgets/split_pane.dart';
import '../overview/overview_page.dart' show importMenuItems;
import '../overview/status_card.dart' show ShareBar;
import '../paper/paper_page.dart';
import 'compare_page.dart';
import 'filter_sheet.dart';
import 'library_strip.dart';
import 'paper_tile.dart';

class LibraryPage extends ConsumerWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focused = ref.watch(focusedPaperProvider);
    final exists = focused != null && ref.watch(paperProvider(focused)) != null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= libraryPaneWidth;
        return SplitPane(
          open: wide && exists,
          onSystemBack: () => letGo(ref),
          width: 420,
          page: _Library(showsPane: wide),
          pane: exists
              ? PaperPane(
                  paperId: focused,
                  onClose: () =>
                      ref.read(focusedPaperProvider.notifier).show(null),
                )
              : null,
        );
      },
    );
  }
}

/// What Escape does in the library before it ends a search: lets go of the
/// selection, then of the open paper. False where there was neither.
bool letGo(WidgetRef ref) {
  if (ref.read(selectionProvider).isNotEmpty) {
    ref.read(selectionProvider.notifier).clear();
  } else if (ref.read(focusedPaperProvider) != null) {
    ref.read(focusedPaperProvider.notifier).show(null);
  } else {
    return false;
  }
  return true;
}

class _Library extends ConsumerStatefulWidget {
  const _Library({required this.showsPane});

  final bool showsPane;

  @override
  ConsumerState<_Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<_Library> {
  final _controller = ScrollController();
  final _focus = FocusNode(debugLabel: 'library');
  GridSpec? _spec;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _open(String id) {
    _focus.requestFocus();
    if (widget.showsPane) {
      final focus = ref.read(focusedPaperProvider.notifier);
      focus.show(ref.read(focusedPaperProvider) == id ? null : id);
    } else {
      showPaper(context, ref, id);
    }
  }

  /// Moves the shown paper by [step] places and keeps it in view.
  void _move(int step) {
    final papers = ref.read(visiblePapersProvider);
    final spec = _spec;
    if (papers.isEmpty || spec == null || !widget.showsPane) {
      return;
    }
    final focused = ref.read(focusedPaperProvider);
    final from = papers.indexWhere((paper) => paper.id == focused);
    final to = from < 0 ? 0 : (from + step).clamp(0, papers.length - 1);
    ref.read(focusedPaperProvider.notifier).show(papers[to].id);
    final position = _controller.position;
    final top = spec.padding.top + (to ~/ spec.columns) * spec.rowExtent;
    final target = position.pixels.clamp(
      math.max(0.0, top + spec.itemHeight + 24 - position.viewportDimension),
      math.max(0.0, top - spec.padding.top),
    );
    if (target != position.pixels) {
      unawaited(
        position.animateTo(
          target.toDouble(),
          duration: commonDuration,
          curve: Easing.standard,
        ),
      );
    }
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final selection = ref.read(selectionProvider.notifier);
    void remove() {
      final selected = ref.read(selectionProvider);
      final focused = ref.read(focusedPaperProvider);
      final ids = selected.isNotEmpty ? selected : {?focused};
      if (ids.isNotEmpty) {
        removePapers(ref, ids);
      }
    }

    return {
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _move(_spec?.columns ?? 1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _move(-(_spec?.columns ?? 1)),
      const SingleActivator(LogicalKeyboardKey.enter): () {
        if (ref.read(focusedPaperProvider) case final id?) {
          readPaper(context, ref, id);
        }
      },
      const SingleActivator(LogicalKeyboardKey.delete): remove,
      // The key marked so on a Mac is this one, and there it takes a ⌘.
      if (defaultTargetPlatform == TargetPlatform.macOS)
        const SingleActivator(LogicalKeyboardKey.backspace, meta: true): remove,
      controlSingleActivator(LogicalKeyboardKey.keyA): () => selection.replace({
        for (final paper in ref.read(visiblePapersProvider)) paper.id,
      }),
    };
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) =>
      event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape &&
          letGo(ref)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  @override
  Widget build(BuildContext context) {
    final papers = ref.watch(visiblePapersProvider);
    final (layout, sort, ascending) = ref.watch(
      settingsProvider.select(
        (state) => (state.libraryLayout, state.sort, state.sortAscending),
      ),
    );
    final filter = ref.watch(filterProvider);
    final isList = layout == LibraryLayout.list;
    final filterAction = IconButtonData(
      glyph: AppGlyphs.filter,
      tooltip: '筛选',
      isSelected: filter.extra > 0,
      onPressed: () => showFilterSheet(context),
    );
    void set(AppSettings Function(AppSettings) edit) =>
        ref.read(settingsProvider.notifier).change(edit);
    return Scaffold(
      title: '文库',
      titleInset: ReadingLayout.pageStart(context),
      searchState: AppBarSearchState(
        query: filter.query.isEmpty ? null : filter.query,
        hintText: '标题、作者、编号、DOI 或笔记',
        onSearch: (query) => ref
            .read(filterProvider.notifier)
            .change((state) => state.copyWith(query: query)),
        // On to the finds, which the arrow keys go through.
        onSubmit: ({required back}) => _focus.requestFocus(),
      ),
      searchActions: [filterAction],
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.sort,
          tooltip: '排序',
          onPressed: null,
          menuItems: () => [
            for (final item in LibrarySort.values)
              PopupMenuItem(
                label: item.label,
                checked: item == sort,
                onPressed: () => set((state) => state.copyWith(sort: item)),
              ),
            PopupMenuItem(
              label: switch (sort) {
                LibrarySort.title ||
                LibrarySort.author => ascending ? '改为按字母正序' : '改为按字母倒序',
                _ => ascending ? '改为从新到旧' : '改为从旧到新',
              },
              glyph: AppGlyphs.swap,
              section: const PopupMenuSection(),
              onPressed: () => set(
                (state) => state.copyWith(sortAscending: !state.sortAscending),
              ),
            ),
          ],
        ),
        filterAction,
        IconButtonData(
          glyph: isList ? PaperGlyphs.grid : PaperGlyphs.list,
          tooltip: isList ? '封面网格' : '列表',
          onPressed: () => set(
            (state) => state.copyWith(
              libraryLayout: isList ? LibraryLayout.grid : LibraryLayout.list,
            ),
          ),
        ),
      ],
      primaryAction: IconButtonData(
        glyph: AppGlyphs.add,
        tooltip: '添加论文',
        onPressed: null,
        menuItems: () => importMenuItems(context, ref),
      ),
      body: CallbackShortcuts(
        bindings: _shortcuts,
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _handleKey,
          // The insets are those the scaffold gives its body.
          child: Builder(
            builder: (context) => Stack(
              children: [
                Positioned.fill(
                  child: FloatingStrip(
                    height: ChipStrip.height,
                    strip: const LibraryStrip(),
                    body: Builder(
                      builder: (context) =>
                          _content(context, papers, isList, filter),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: context.bottomInset + 6,
                  child: const _Floating(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context,
    List<Paper> papers,
    bool isList,
    LibraryFilter filter,
  ) {
    final any = ref.watch(
      libraryProvider.select((state) => state.works.isNotEmpty),
    );
    final empty = papers.isEmpty;
    final identifier = empty && !filter.narrowed
        ? PaperIdentifier.parse(filter.query)
        : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        _grid(context, papers, isList),
        SpringFade(
          visible: empty,
          scale: 0.96,
          child: !empty
              ? null
              : any || filter.query.isNotEmpty
              ? EmptyState(
                  clearsBar: true,
                  glyph: AppGlyphs.search,
                  title: '没有符合条件的论文',
                  detail: filter.narrowed
                      ? filter.query.isEmpty
                            ? '换一个视图，或放宽筛选条件'
                            : '可以放宽筛选条件，保留当前搜索词'
                      : identifier != null
                      ? '库中没有这个编号，可以先添加题录，稍后再补 PDF'
                      : '换个关键词，或粘贴 DOI、arXiv 链接查找',
                  action: TonalButton(
                    onPressed: () {
                      if (filter.narrowed) {
                        ref
                            .read(filterProvider.notifier)
                            .change(
                              (state) => LibraryFilter(query: state.query),
                            );
                      } else if (identifier != null) {
                        unawaited(
                          importIdentifier(
                            context,
                            ref,
                            initial: identifier.value,
                          ),
                        );
                      } else {
                        context
                            .findAncestorStateOfType<ScaffoldState>()
                            ?.handleExitSearching();
                      }
                    },
                    label: filter.narrowed
                        ? '清除筛选'
                        : identifier != null
                        ? '按编号添加…'
                        : '清除搜索',
                  ),
                )
              : EmptyState(
                  clearsBar: true,
                  glyph: PaperGlyphs.library,
                  title: '从第一篇论文开始',
                  detail: readsFolders
                      ? '把 PDF、BibTeX 或整个文件夹拖进窗口，也可以点这里选择'
                      : '选择 PDF 或 BibTeX 文件，可以一次选多个',
                  action: FilledButton(
                    onPressed: () => unawaited(pickAndImport(ref)),
                    child: const Text('选择文件'),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _grid(BuildContext context, List<Paper> papers, bool isList) {
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final padding = EdgeInsets.fromLTRB(
      ReadingLayout.pageStart(context),
      context.contentTopPadding + ReadingLayout.gap,
      context.listInsets.margin,
      context.bottomInset + 84,
    );
    GridSpec gridOf(double width) {
      const gap = ReadingLayout.gap;
      final room = width - padding.horizontal;
      final columns = math.max(2, ((room + gap) / (168 + gap)).floor());
      final cell = (room - gap * (columns - 1)) / columns;
      return GridSpec(
        columns: columns,
        itemHeight: cell * 1.16 + tileTextHeight(textScale),
        gap: gap,
        rowGap: gap,
        padding: padding,
      );
    }

    GridSpec listOf(double width) => GridSpec(
      columns: 1,
      itemHeight: tileRowHeight(textScale),
      rowGap: ReadingLayout.gap,
      padding: padding,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final grid = gridOf(width);
        final list = listOf(width);
        _spec = isList ? list : grid;
        return TileFrame(
          isList: isList,
          gridCell: grid.rectOf(0, width).size,
          listCell: list.rectOf(0, width).size,
          onOpen: _open,
          child: MotionGrid<Paper>(
            controller: _controller,
            items: papers,
            keyOf: (paper) => paper.id,
            structure: isList,
            specOf: isList ? listOf : gridOf,
            builder: (context, paper, index) => PaperTile(paperId: paper.id),
          ),
        );
      },
    );
  }
}

/// What floats over the foot of the grid: the bar for ticked papers, or how
/// far an import has come.
class _Floating extends ConsumerWidget {
  const _Floating();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final importing = ref.watch(importProgressProvider);
    final selection = ref.watch(selectionProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        StackedRise(
          visible: importing != null,
          child: importing == null
              ? null
              : Plate(
                  child: SizedBox(
                    width: 220,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        RollingText(
                          '正在导入 ${importing.$1} / ${importing.$2}',
                          style: AppTextStyle.footnote
                              .of(context, emphasized: true)
                              .toTabular,
                        ),
                        ShareBar(value: importing.$1 / importing.$2),
                      ],
                    ),
                  ),
                ),
        ),
        StackedRise(
          visible: selection.isNotEmpty,
          child: selection.isEmpty ? null : _BatchBar(ids: selection),
        ),
      ],
    );
  }
}

class _BatchBar extends ConsumerWidget {
  const _BatchBar({required this.ids});

  final Set<String> ids;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final papers = [for (final id in ids) ?library.papers[id]];
    final notifier = ref.read(libraryProvider.notifier);
    final nasReady = ref.watch(
      settingsProvider.select((s) => s.nasEnabled && s.hasNasEndpoint),
    );
    final canRemoteAnalyze =
        nasReady &&
        papers.any((p) => !p.demo && p.kind != PaperKind.manuscript);
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    final roomy = MediaQuery.sizeOf(context).width >= 600;
    return Plate(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: RollingText('已选 ${ids.length} 篇', style: style.toTabular),
            ),
          ),
          TonalButton(
            glyph: PaperGlyphs.balance,
            label: '对比',
            onPressed: papers.isEmpty
                ? null
                : () => openComparison(context, papers.map((p) => p.id)),
          ),
          if (canRemoteAnalyze && roomy)
            TonalButton(
              glyph: PaperGlyphs.robot,
              label: 'Agent 解析',
              onPressed: () =>
                  unawaited(showRemoteAnalyzeSheet(context, ref, papers)),
            )
          else if (canRemoteAnalyze)
            IconButton(
              tooltip: '远程 Agent 批量解析',
              onPressed: () =>
                  unawaited(showRemoteAnalyzeSheet(context, ref, papers)),
              icon: const GlyphIcon(PaperGlyphs.robot),
            ),
          PopupAnchor(
            popupBuilder: (_) =>
                PopupMenu(items: collectionMenuItems(context, ref, papers)),
            targetBuilder: (open) => IconButton(
              tooltip: '加入合集',
              onPressed: open,
              icon: const GlyphIcon(PaperGlyphs.folder),
            ),
          ),
          SpringReveal(
            axis: Axis.horizontal,
            visible: roomy,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '标为已读',
                  onPressed: () => setReading(ref, ids, ReadState.read),
                  icon: const GlyphIcon(AppGlyphs.checkDouble),
                ),
                IconButton(
                  tooltip: '加星标',
                  onPressed: () => notifier.editPapers(
                    ids,
                    (paper) => paper.copyWith(starred: true),
                  ),
                  icon: const GlyphIcon(AppGlyphs.star),
                ),
                IconButton(
                  tooltip: '复制引用',
                  onPressed: () => copyCitations(
                    ref,
                    papers,
                    ref.read(settingsProvider).citationStyle,
                  ),
                  icon: const GlyphIcon(PaperGlyphs.quote),
                ),
              ],
            ),
          ),
          PopupAnchor(
            popupBuilder: (_) => PopupMenu(
              items: paperMenuItems(context, ref, papers),
              maxVisibleItems: 12,
            ),
            targetBuilder: (open) => IconButton(
              tooltip: '更多',
              onPressed: open,
              icon: const GlyphIcon(AppGlyphs.more),
            ),
          ),
          IconButton(
            tooltip: '取消选择',
            onPressed: ref.read(selectionProvider.notifier).clear,
            icon: const GlyphIcon(AppGlyphs.close),
          ),
        ],
      ),
    );
  }
}
