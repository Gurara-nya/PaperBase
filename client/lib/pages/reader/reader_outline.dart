import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../ui/ui.dart';
import '../../widgets/blocks.dart';
import 'reader_controller.dart';

/// The headings of a paper and its pages, with a mark on where one is.
class ReaderOutline extends StatefulWidget {
  const ReaderOutline({super.key, required this.reader});

  final ReaderController reader;

  @override
  State<ReaderOutline> createState() => _ReaderOutlineState();
}

class _ReaderOutlineState extends State<ReaderOutline> {
  static const _perRow = 3;
  static const _gap = 12.0;

  List<({PdfOutlineNode node, int depth})>? _nodes;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final nodes = <({PdfOutlineNode node, int depth})>[];
    void add(List<PdfOutlineNode> list, int depth) {
      for (final node in list) {
        nodes.add((node: node, depth: depth));
        add(node.children, depth + 1);
      }
    }

    try {
      add(await widget.reader.document!.loadOutline(), 0);
    } on Object {
      // A paper without a readable outline still has pages.
    }
    if (mounted) {
      setState(() => _nodes = nodes);
    }
  }

  /// The heading last gone to and where that led, null while on the way. It
  /// stays the current one until the paper is moved from there.
  int? _chosen;
  Offset? _arrived;

  Future<void> _goTo(int index, PdfDest dest) async {
    setState(() {
      _chosen = index;
      _arrived = null;
    });
    await widget.reader.goToDest(dest);
    if (mounted && _chosen == index) {
      _arrived = widget.reader.viewer.centerPosition;
    }
  }

  int _currentOf(List<({PdfOutlineNode node, int depth})> nodes) {
    final viewer = widget.reader.viewer;
    final view = viewer.visibleRect;
    if (_chosen case final chosen?) {
      final arrived = _arrived;
      if (arrived == null ||
          (view.center - arrived).distance < view.height * 0.05) {
        return chosen;
      }
      _chosen = null;
    }
    // Just under the top, where a heading lands. Over the last screen it moves
    // on to the foot, for the headings that never get up there.
    final left = (viewer.documentSize.height - view.bottom) / view.height;
    final line = view.top + view.height * (1 - 0.88 * left.clamp(0.0, 1.0));
    var current = -1;
    for (final (index, entry) in nodes.indexed) {
      final dest = entry.node.dest;
      if (dest != null && widget.reader.topOf(dest) <= line) {
        current = index;
      }
    }
    return current;
  }

  @override
  Widget build(BuildContext context) {
    final reader = widget.reader;
    final document = reader.document;
    final nodes = _nodes;
    if (document == null) {
      return const SizedBox.shrink();
    }
    final colorScheme = context.colorScheme;
    final row = 34 * MediaQuery.textScalerOf(context).scale(1);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.list(
            children: [
              SpringSize(
                child: nodes == null || nodes.isEmpty
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 18),
                        child: Stretch(
                          title: '章节',
                          child: Block(
                            padding: const EdgeInsets.all(6),
                            child: ListenableBuilder(
                              listenable: reader.viewer,
                              builder: (context, _) {
                                final current = _currentOf(nodes);
                                return Stack(
                                  children: [
                                    SpringBuilder(
                                      value: current < 0 ? 0 : current * row,
                                      spring: Springs.layout,
                                      epsilon: 0.1,
                                      builder: (context, top, child) =>
                                          Positioned(
                                            left: 0,
                                            right: 0,
                                            top: top,
                                            height: row,
                                            child: child!,
                                          ),
                                      child: AnimatedOpacity(
                                        duration: context.motionDuration(
                                          midDuration,
                                        ),
                                        opacity: current < 0 ? 0 : 1,
                                        child: DecoratedBox(
                                          decoration: ShapeDecoration(
                                            color:
                                                colorScheme.primary.opacity12,
                                            shape: AppShape.all(14),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Column(
                                      children: [
                                        for (final (index, entry)
                                            in nodes.indexed)
                                          _Heading(
                                            height: row,
                                            title: entry.node.title,
                                            depth: entry.depth,
                                            page: entry.node.dest?.pageNumber,
                                            current: index == current,
                                            onPressed: entry.node.dest == null
                                                ? null
                                                : () => unawaited(
                                                    _goTo(
                                                      index,
                                                      entry.node.dest!,
                                                    ),
                                                  ),
                                          ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
              ),
              Stretch(
                title: '${document.pages.length} 页',
                child: const SizedBox.shrink(),
              ),
            ],
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, context.bottomInset + 24),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) => SliverList.separated(
              itemCount: (document.pages.length / _perRow).ceil(),
              separatorBuilder: (_, _) => const SizedBox(height: _gap),
              itemBuilder: (context, row) => ListenableBuilder(
                listenable: reader.viewer,
                builder: (context, _) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: _gap,
                  children: [
                    for (final page
                        in document.pages.skip(row * _perRow).take(_perRow))
                      _PageThumb(
                        document: document,
                        page: page,
                        // A hair less than its share, which rounding could
                        // make too much.
                        width:
                            (constraints.crossAxisExtent -
                                    _gap * (_perRow - 1)) /
                                _perRow -
                            0.01,
                        current: page.pageNumber == reader.viewer.pageNumber,
                        onPressed: () =>
                            unawaited(reader.jump(page: page.pageNumber)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading({
    required this.height,
    required this.title,
    required this.depth,
    required this.page,
    required this.current,
    required this.onPressed,
  });

  final double height;
  final String title;
  final int depth;
  final int? page;
  final bool current;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return SizedBox(
      height: height,
      child: PressSurface(
        fill: Colors.transparent,
        shape: AppShape.all(14),
        childFills: true,
        onPressed: onPressed,
        child: Padding(
          padding: EdgeInsets.only(left: 12 + 14.0 * depth, right: 12),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context, emphasized: depth == 0)
                      .copyWith(
                        color: current
                            ? colorScheme.primary
                            : colorScheme.onSurface,
                      ),
                ),
              ),
              if (page != null)
                Text(
                  '$page',
                  style: AppTextStyle.caption1
                      .of(context)
                      .toTabular
                      .copyWith(color: colorScheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PageThumb extends StatelessWidget {
  const _PageThumb({
    required this.document,
    required this.page,
    required this.width,
    required this.current,
    required this.onPressed,
  });

  final PdfDocument document;
  final PdfPage page;
  final double width;
  final bool current;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final shape = AppShape.all(10);
    return SizedBox(
      width: width,
      child: Column(
        spacing: 5,
        children: [
          PressSurface(
            fill: const Color(0xFFFFFFFF),
            shape: shape,
            clipsChild: true,
            childFills: true,
            onPressed: onPressed,
            child: SizedBox(
              width: width,
              height: width * page.height / page.width,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PdfPageView(
                    document: document,
                    pageNumber: page.pageNumber,
                    // Drawn in its own time, so it fades in on the blank page.
                    decorationBuilder: (_, _, _, image) => image == null
                        ? const SizedBox.shrink()
                        : SpringBuilder(
                            from: 0,
                            value: 1,
                            spring: Springs.fade,
                            builder: (context, value, child) => Opacity(
                              opacity: value.clamp(0, 1),
                              child: child,
                            ),
                            child: image,
                          ),
                  ),
                  AnimatedContainer(
                    duration: context.motionDuration(commonDuration),
                    curve: Easing.standard,
                    decoration: ShapeDecoration(
                      shape: shape.copyWith(
                        side: BorderSide(
                          color: current
                              ? colorScheme.primary
                              : colorScheme.outlineVariant,
                          width: current ? 2.5 : 0.8,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Text(
            '${page.pageNumber}',
            style: AppTextStyle.caption1
                .of(context, emphasized: current)
                .toTabular
                .copyWith(
                  color: current
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }
}
