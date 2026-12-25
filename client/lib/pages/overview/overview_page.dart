import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/import_flow.dart';
import '../../data/importer.dart';
import '../../ui/dash/dash.dart';
import '../../ui/ui.dart';
import 'activity_card.dart';
import 'reading_cards.dart';
import 'status_card.dart';

enum _Tile {
  status,
  added,
  queries,
  mode,
  autoIndex,
  access,
  reading,
  care,
  makeup,
  activity,
  collections,
}

/// The library at a glance, laid out as FlClash lays out its dashboard.
class OverviewPage extends ConsumerWidget {
  const OverviewPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      title: '概览',
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: '添加论文',
          onPressed: null,
          menuItems: () => importMenuItems(context, ref),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, constraints) => DashMetricsScope(
          size: constraints.biggest,
          child: _Board(size: constraints.biggest),
        ),
      ),
    );
  }
}

List<PopupMenuItem> importMenuItems(BuildContext context, WidgetRef ref) => [
  PopupMenuItem(
    label: '选择文件…',
    subtitle: 'PDF 或 BibTeX',
    glyph: AppGlyphs.importFile,
    onPressed: () => pickAndImport(ref),
  ),
  if (readsFolders)
    PopupMenuItem(
      label: '选择文件夹…',
      subtitle: '连同子文件夹里的 PDF',
      glyph: PaperGlyphs.folder,
      onPressed: () => pickFolderAndImport(ref),
    ),
  PopupMenuItem(
    label: '按 DOI 或 arXiv 编号…',
    glyph: AppGlyphs.link,
    onPressed: () => importIdentifier(context, ref),
  ),
];

class _Board extends StatelessWidget {
  const _Board({required this.size});

  final Size size;

  static const _cards = <_Tile, Widget>{
    _Tile.status: StatusCard(),
    _Tile.added: AddedCard(),
    _Tile.queries: QueriesCard(),
    _Tile.mode: SearchModeCard(),
    _Tile.autoIndex: AutoIndexCard(),
    _Tile.access: AgentAccessCard(),
    _Tile.reading: ReadingCard(),
    _Tile.care: CareCard(),
    _Tile.makeup: MakeupCard(),
    _Tile.activity: ActivityCard(),
    _Tile.collections: CollectionsCard(),
  };

  @override
  Widget build(BuildContext context) {
    final metrics = DashMetrics.of(context);
    final phone = dashIsPhone(size.width);
    final columns = dashColumnsOf(size.width);
    final side = phone ? dashPhoneSideOf(size.width) : 16.0;
    final padding = EdgeInsets.only(
      top: context.contentTopPadding + 4,
      bottom: context.bottomInset + 16,
    );
    return SingleChildScrollView(
      padding: padding,
      child: MotionFlow(
        structure: (phone, columns),
        items: [
          for (final tile in _Tile.values)
            FlowItem(key: tile, child: _cards[tile]!),
        ],
        // The margin is part of it, so that the cards glide to a new one.
        layout: (width) => _place(
          width,
          side,
          metrics,
          phone,
          columns,
          size.height - padding.vertical,
        ),
      ),
    );
  }

  static FlowResult _place(
    double width,
    double side,
    DashMetrics metrics,
    bool phone,
    int columns,
    double room,
  ) {
    final gap = metrics.gap;
    final rects = <_Tile, Rect>{};
    var top = 0.0;

    /// Shares a row of [height] among [tiles] by their spans.
    void row(double height, List<(_Tile, int)> tiles) {
      final spans = tiles.fold(0, (sum, tile) => sum + tile.$2);
      final unit = (width - side * 2 - gap * (spans - 1)) / spans;
      var left = side;
      for (final (tile, span) in tiles) {
        final extent = unit * span + gap * (span - 1);
        rects[tile] = Rect.fromLTWH(left, top, extent, height);
        left += extent + gap;
      }
      top += height + gap;
    }

    final charts = metrics.pick(148, 176, 156) * metrics.scale;
    final list = 360.0 * metrics.scale;
    if (phone) {
      row(metrics.topRow, const [(_Tile.status, 1)]);
      row(metrics.controlRow, const [(_Tile.mode, 1)]);
      row(charts, const [(_Tile.added, 1), (_Tile.queries, 1)]);
      row(metrics.middleRow, const [(_Tile.reading, 1)]);
      row(metrics.controlRow, const [(_Tile.autoIndex, 1)]);
      row(metrics.controlRow, const [(_Tile.access, 1)]);
      row(190 * metrics.scale, const [(_Tile.care, 1), (_Tile.makeup, 1)]);
      row(list, const [(_Tile.activity, 1)]);
      row(300 * metrics.scale, const [(_Tile.collections, 1)]);
    } else if (columns == 2) {
      row(metrics.topRow, const [(_Tile.status, 1)]);
      row(charts, const [(_Tile.added, 1), (_Tile.queries, 1)]);
      row(metrics.controlRow, const [(_Tile.mode, 1)]);
      row(metrics.controlRow, const [(_Tile.autoIndex, 1), (_Tile.access, 1)]);
      row(metrics.middleRow, const [(_Tile.reading, 1)]);
      row(metrics.middleRow, const [(_Tile.care, 1), (_Tile.makeup, 1)]);
      row(list, const [(_Tile.activity, 1)]);
      row(300 * metrics.scale, const [(_Tile.collections, 1)]);
    } else {
      row(metrics.topRow, const [
        (_Tile.status, 2),
        (_Tile.added, 1),
        (_Tile.queries, 1),
      ]);
      row(metrics.controlRow, const [
        (_Tile.mode, 2),
        (_Tile.autoIndex, 1),
        (_Tile.access, 1),
      ]);
      row(metrics.middleRow, const [
        (_Tile.reading, 2),
        (_Tile.care, 1),
        (_Tile.makeup, 1),
      ]);
      row(math.max(300 * metrics.scale, room - top), const [
        (_Tile.activity, 3),
        (_Tile.collections, 1),
      ]);
    }
    return (
      height: top - gap,
      rects: [for (final tile in _Tile.values) rects[tile]!],
    );
  }
}
