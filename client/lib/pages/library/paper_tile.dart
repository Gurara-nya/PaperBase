import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/marks.dart';
import '../../widgets/open.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/paper_cover.dart';
import '../overview/status_card.dart' show ShareBar;

/// What the tiles of a library need to know about their surroundings.
class TileFrame extends InheritedWidget {
  const TileFrame({
    super.key,
    required this.isList,
    required this.gridCell,
    required this.listCell,
    required this.onOpen,
    required super.child,
  });

  final bool isList;

  /// Where a cell ends up in either arrangement; text is laid out for that
  /// from the start and does not wrap anew on the way.
  final Size gridCell;
  final Size listCell;

  /// A plain tap on a paper.
  final ValueChanged<String> onOpen;

  static TileFrame of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TileFrame>()!;

  @override
  bool updateShouldNotify(TileFrame oldWidget) =>
      isList != oldWidget.isList ||
      gridCell != oldWidget.gridCell ||
      listCell != oldWidget.listCell;
}

const _pad = ReadingLayout.gap;
const _cornerWidth = 60.0;

/// The part of a grid cell under its cover.
double tileTextHeight(double textScale) => 100 * textScale;

double tileRowHeight(double textScale) => 58 + 30 * textScale;

/// A paper in the library, as a cover with text under it or as a row. Between
/// the two the cover travels and the texts change over.
class PaperTile extends ConsumerStatefulWidget {
  const PaperTile({super.key, required this.paperId});

  final String paperId;

  @override
  ConsumerState<PaperTile> createState() => _PaperTileState();
}

class _PaperTileState extends ConsumerState<PaperTile> {
  static const _doubleTap = Duration(milliseconds: 320);

  var _hovered = false;
  DateTime? _tapped;

  /// What the tile goes on showing as it leaves with its paper.
  Paper? _last;

  void _handleTap(Paper paper) {
    final selection = ref.read(selectionProvider.notifier);
    final keys = HardwareKeyboard.instance;
    if (ref.read(selectionProvider).isNotEmpty ||
        keys.isControlPressed ||
        keys.isMetaPressed) {
      selection.toggle(paper.id);
      return;
    }
    // The first tap acts at once, so there is no waiting for a second.
    final now = DateTime.now();
    final last = _tapped;
    _tapped = now;
    if (last != null && now.difference(last) < _doubleTap) {
      _tapped = null;
      readPaper(context, ref, paper.id);
      return;
    }
    TileFrame.of(context).onOpen(paper.id);
  }

  @override
  Widget build(BuildContext context) {
    final paper = ref.watch(paperProvider(widget.paperId)) ?? _last;
    if (paper == null) {
      return const SizedBox.shrink();
    }
    _last = paper;
    final frame = TileFrame.of(context);
    final colorScheme = context.colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final selecting = ref.watch(
      selectionProvider.select((state) => state.isNotEmpty),
    );
    final selected = ref.watch(
      selectionProvider.select((state) => state.contains(paper.id)),
    );
    final focused = ref.watch(
      focusedPaperProvider.select((state) => state == paper.id),
    );
    final work = ref.watch(
      queueProvider.select(
        (state) => state.current == paper.id ? state.share : null,
      ),
    );
    final cover = PaperCover(
      paper: paper,
      radius: ReadingLayout.cardRadius - _pad,
    );
    final rowHeight = tileRowHeight(textScale);
    final gridCover = Size(
      frame.gridCell.width - _pad * 2,
      frame.gridCell.height - _pad - tileTextHeight(textScale),
    );
    final listCover = Size((rowHeight - _pad * 2) * 0.76, rowHeight - _pad * 2);
    final listTextRoom =
        frame.listCell.width -
        (_pad + listCover.width + ReadingLayout.gap) -
        _pad -
        _cornerWidth -
        6;
    final active = _hovered || focused;

    Widget layout(double t, BoxConstraints box) {
      // At rest in the grid the cover fills whatever the cell is; on the way
      // it goes between the two sizes it leaves and reaches.
      final coverSize = t <= 0
          ? Size(
              math.max(0, box.maxWidth - _pad * 2),
              math.max(0, box.maxHeight - _pad - tileTextHeight(textScale)),
            )
          : Size(
              math.max(0, lerpDouble(gridCover.width, listCover.width, t)!),
              math.max(0, lerpDouble(gridCover.height, listCover.height, t)!),
            );
      final gridShare = (1 - t / 0.4).clamp(0.0, 1.0);
      final listShare = ((t - 0.4) / 0.6).clamp(0.0, 1.0);
      final gridWidth =
          (t <= 0 ? box.maxWidth : frame.gridCell.width) - _pad * 2;
      final listLeft = _pad + coverSize.width + ReadingLayout.gap;
      final buttons = _pad + 6;
      return Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          Positioned(
            left: _pad,
            top: _pad,
            width: coverSize.width,
            height: coverSize.height,
            child: cover,
          ),
          if (gridShare > 0)
            Positioned(
              left: _pad + 2,
              top: _pad + coverSize.height + 9,
              width: math.max(0, gridWidth - 4),
              height: tileTextHeight(textScale) - 17,
              child: gridShare >= 0.999
                  ? _GridText(paper: paper)
                  : Opacity(opacity: gridShare, child: _GridText(paper: paper)),
            ),
          if (listShare > 0)
            Positioned(
              left: listLeft,
              top: 0,
              height: box.maxHeight,
              width: math.max(
                0,
                (t >= 1 ? box.maxWidth : frame.listCell.width) -
                    listLeft -
                    _pad -
                    _cornerWidth -
                    6,
              ),
              child: listShare >= 0.999
                  ? _ListText(paper: paper, room: listTextRoom)
                  : Opacity(
                      opacity: listShare,
                      child: _ListText(paper: paper, room: listTextRoom),
                    ),
            ),
          Positioned(
            left: _pad,
            top: _pad + coverSize.height - 5,
            width: coverSize.width,
            height: 5,
            child: SpringFade(
              visible: work != null,
              child: ShareBar(value: work ?? 1, height: 5),
            ),
          ),
          Positioned(
            left: buttons - 2 * t,
            top: buttons - 2 * t,
            child: SpringFade(
              visible: selecting,
              scale: 0.5,
              child: _Tick(on: selected),
            ),
          ),
          Positioned(
            right: lerpDouble(buttons, _pad, t.clamp(0, 1)),
            top: lerpDouble(buttons, (rowHeight - 30) / 2, t.clamp(0, 1)),
            child: SpringFade(
              visible:
                  !selecting &&
                  (active ||
                      paper.starred ||
                      frame.isList ||
                      context.isMobileView),
              scale: 0.7,
              child: _Corner(paper: paper, shows: active || frame.isList),
            ),
          ),
        ],
      );
    }

    return MenuRegion(
      menuBuilder: (context) {
        final selection = ref.read(selectionProvider);
        final library = ref.read(libraryProvider);
        return paperMenuItems(
          context,
          ref,
          selection.contains(paper.id)
              ? [for (final id in selection) ?library.papers[id]]
              : [paper],
          allowSelection: selection.isEmpty,
        );
      },
      child: MouseRegion(
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: PressSurface(
          fill: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.all(ReadingLayout.cardRadius),
          side: BorderSide(
            color: colorScheme.primary.withValues(
              alpha: selected || focused ? 1 : 0,
            ),
            width: 2.5,
          ),
          clipsChild: true,
          childFills: true,
          onPressed: () => _handleTap(paper),
          child: Semantics(
            label: '${paper.title}，${paper.authorLine}',
            selected: selected || focused,
            child: SpringBuilder(
              value: frame.isList ? 1 : 0,
              spring: Springs.layout,
              builder: (context, t, _) =>
                  LayoutBuilder(builder: (context, box) => layout(t, box)),
            ),
          ),
        ),
      ),
    );
  }
}

class _Tick extends StatelessWidget {
  const _Tick({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SpringBuilder(
      value: on ? 1 : 0,
      spring: Springs.lively,
      builder: (context, value, _) {
        final share = value.clamp(0.0, 1.0);
        return Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Color.lerp(
              colorScheme.surface.withValues(alpha: 0.85),
              colorScheme.primary,
              share,
            ),
            border: Border.all(
              width: 1.5,
              color: Color.lerp(
                colorScheme.outline,
                colorScheme.primary,
                share,
              )!,
            ),
          ),
          child: Transform.scale(
            scale: value,
            child: Center(
              child: GlyphIcon(
                AppGlyphs.check,
                size: 15,
                color: colorScheme.onPrimary,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Star and menu, over the cover or at the end of the row.
class _Corner extends ConsumerWidget {
  const _Corner({required this.paper, required this.shows});

  final Paper paper;

  /// Off, only a star that is set stays.
  final bool shows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme).withValues(alpha: 0.92),
        shape: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CornerButton(
            tooltip: paper.starred ? '取消星标' : '加星标',
            onPressed: () => ref
                .read(libraryProvider.notifier)
                .editPaper(
                  paper.id,
                  (own) => own.copyWith(starred: !own.starred),
                ),
            child: StarGlyph(starred: paper.starred, size: 17),
          ),
          SpringReveal(
            visible: shows,
            axis: Axis.horizontal,
            alignment: AlignmentDirectional.centerEnd,
            child: PopupAnchor(
              popupBuilder: (_) => PopupMenu(
                items: paperMenuItems(context, ref, [
                  paper,
                ], allowSelection: true),
                maxVisibleItems: 12,
              ),
              targetBuilder: (open) => _CornerButton(
                tooltip: '更多',
                onPressed: () => unawaited(Future.sync(open)),
                child: GlyphIcon(
                  AppGlyphs.more,
                  size: 17,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CornerButton extends StatelessWidget {
  const _CornerButton({
    required this.tooltip,
    required this.onPressed,
    required this.child,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: PressSurface(
      fill: Colors.transparent,
      shape: AppShape.circle,
      onPressed: onPressed,
      child: SizedBox.square(dimension: 30, child: Center(child: child)),
    ),
  );
}

String readingLabelOf(Paper paper) => paper.reading == ReadState.reading
    ? '在读 ${(paper.progress * 100).round()}%'
    : paper.reading.label;

class _Dots extends ConsumerWidget {
  const _Dots({required this.paper, this.room = double.infinity});

  static const _size = 8.0;
  static const _gap = 3.0;

  final Paper paper;

  /// What does not fit into it stays away.
  final double room;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collections = ref.watch(
      libraryProvider.select((state) => state.collections),
    );
    final own = [
      for (final entry in collections)
        if (paper.collections.contains(entry.id)) entry,
    ];
    final most = math.min(4.0, (room + _gap) / (_size + _gap)).floor();
    return Transform.translate(
      // The row puts its gap ahead of the first dot as well.
      offset: const Offset(-_gap, 0),
      child: MotionRow(
        gap: _gap,
        children: [
          for (final entry in own.take(math.max(0, most)))
            Tooltip(
              key: ValueKey(entry.id),
              message: entry.name,
              child: CollectionDot(color: entry.color, size: _size),
            ),
        ],
      ),
    );
  }
}

/// The year and the dots of a paper, as many as there is room for.
class _YearAndDots extends StatelessWidget {
  const _YearAndDots({required this.paper, required this.style});

  static const _gap = 7.0;

  final Paper paper;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final year = paper.year == null
          ? 0.0
          : RollingNumber.widthOf(context, 4, style) + _gap;
      return OverflowBox(
        // One more than fit is seen while it is on its way out.
        maxWidth: double.infinity,
        fit: OverflowBoxFit.deferToChild,
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SpringReveal(
              visible: year > 0 && box.maxWidth >= year,
              axis: Axis.horizontal,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: _gap),
                child: SwapText('${paper.year ?? ''}', style: style),
              ),
            ),
            _Dots(paper: paper, room: box.maxWidth - year - _gap),
          ],
        ),
      );
    },
  );
}

class _GridText extends ConsumerWidget {
  const _GridText({required this.paper});

  final Paper paper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = context.colorScheme;
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    final remoteStatus = ref.watch(
      remoteAgentProvider.select(
        (s) => paper.demo ? null : s.activeJobForPaper(paper.id)?.status,
      ),
    );
    final quiet = paper.state == IndexState.ready && remoteStatus == null;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Keep the author and year on common baselines even when only one
        // title wraps or only one paper has an indexing badge.
        SizedBox(
          height: 2 * AppTextStyle.footnote.leading * scale,
          child: ChangingText(
            paper.title,
            maxLines: 2,
            style: AppTextStyle.footnote.of(context, emphasized: true),
          ),
        ),
        const SizedBox(height: 2),
        ChangingText(paper.authorLine, style: caption),
        const Spacer(),
        SizedBox(
          height: Pill.height * scale,
          child: LayoutBuilder(
            builder: (context, line) => Row(
              children: [
                Expanded(
                  child: _YearAndDots(paper: paper, style: caption),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: line.maxWidth),
                  child: SpringSwap(
                    axis: Axis.horizontal,
                    alignment: AlignmentDirectional.centerEnd,
                    child: quiet
                        ? Text(
                            readingLabelOf(paper),
                            key: ValueKey(readingLabelOf(paper)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption.copyWith(
                              color: paper.reading == ReadState.reading
                                  ? colorScheme.primary
                                  : null,
                            ),
                          )
                        : StatePill(key: const ValueKey('state'), paper: paper),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ListText extends StatelessWidget {
  const _ListText({required this.paper, required this.room});

  final Paper paper;

  /// The width it ends up with, which a row on its way there may not have yet.
  final double room;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final caption = AppTextStyle.caption1
        .of(context)
        .toTabular
        .copyWith(color: colorScheme.onSurfaceVariant);
    return LayoutBuilder(
      builder: (context, box) {
        // Columns give way one after the other as the row gets narrower, and
        // at once where it is bound to, so the title is never squeezed.
        final width = math.min(box.maxWidth, room);
        // Reserve the same width for every badge and date. A five-character
        // status still needs room for its dot and padding at larger scales.
        final extra = (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(
          0.0,
          6.0,
        );
        Widget column(double from, double size, Widget child) => SpringReveal(
          visible: width >= from,
          axis: Axis.horizontal,
          alignment: AlignmentDirectional.centerEnd,
          spring: Springs.size,
          child: SizedBox(width: size, child: child),
        );

        return Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  ChangingText(
                    paper.title,
                    style: AppTextStyle.subheadline.of(
                      context,
                      emphasized: true,
                    ),
                  ),
                  ChangingText(paper.authorLine, style: caption),
                  Row(
                    spacing: 7,
                    children: [
                      Flexible(
                        child: SwapText(
                          paper.sourceLine.isEmpty
                              ? paper.kind.label
                              : paper.sourceLine,
                          style: caption,
                        ),
                      ),
                      _Dots(paper: paper),
                    ],
                  ),
                ],
              ),
            ),
            column(
              480,
              108,
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 2,
                  children: [
                    WaveProgress(value: paper.progress, amplitude: 2),
                    ChangingText(readingLabelOf(paper), style: caption),
                  ],
                ),
              ),
            ),
            column(
              330 + extra * 5,
              106 + extra * 5,
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: StatePill(paper: paper),
              ),
            ),
            column(
              620 + extra * 10,
              92 + extra * 5,
              Text(
                relativeTime(paper.addedAt),
                textAlign: TextAlign.end,
                maxLines: 1,
                style: caption,
              ),
            ),
          ],
        );
      },
    );
  }
}
