import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'spring.dart';

/// One child of a [MotionStack]: where it belongs, and how far it still is
/// from there.
class MotionCell {
  MotionCell(this.key, this.rect, this.child);

  final Object key;

  /// Where the cell belongs in the current layout.
  Rect rect;
  Widget child;
  bool leaving = false;

  final x = SpringScalar();
  final y = SpringScalar();
  final width = SpringScalar();
  final height = SpringScalar();

  /// Distance of the opacity from its target.
  final fade = SpringScalar();

  Rect get visual => Rect.fromLTWH(
    rect.left + x.x,
    rect.top + y.x,
    math.max(0, rect.width + width.x),
    math.max(0, rect.height + height.x),
  );

  double get opacity => ((leaving ? 0.0 : 1.0) + fade.x).clamp(0.0, 1.0);

  bool get isAtRest =>
      x.isAtRest &&
      y.isAtRest &&
      width.isAtRest &&
      height.isAtRest &&
      fade.isAtRest;

  /// Moves the target without moving what is seen.
  void moveTo(Rect target) {
    x.x += rect.left - target.left;
    y.x += rect.top - target.top;
    width.x += rect.width - target.width;
    height.x += rect.height - target.height;
    rect = target;
  }

  void leave() {
    if (!leaving) {
      fade.x += 1;
      leaving = true;
    }
  }

  void enter() {
    if (leaving) {
      fade.x -= 1;
      leaving = false;
    }
  }

  void stop() {
    x.stop();
    y.stop();
    width.stop();
    height.stop();
    fade.stop();
  }

  bool step(double dt) {
    var moving = x.step(dt, Springs.layout);
    moving = y.step(dt, Springs.layout) || moving;
    moving = width.step(dt, Springs.layout) || moving;
    moving = height.step(dt, Springs.layout) || moving;
    return fade.step(dt, Springs.fade, epsilon: 0.004) || moving;
  }
}

class _CellParentData extends ContainerBoxParentData<RenderBox> {
  MotionCell? cell;
}

class _CellSlot extends ParentDataWidget<_CellParentData> {
  _CellSlot({required this.cell})
    : super(key: ValueKey(cell.key), child: cell.child);

  final MotionCell cell;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as _CellParentData;
    if (!identical(data.cell, cell)) {
      data.cell = cell;
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _MotionStackBox;
}

/// Lays each cell out at the rect its springs show.
class _MotionStackBox extends MultiChildRenderObjectWidget {
  _MotionStackBox({
    required this.motion,
    required this.height,
    required List<MotionCell> cells,
  }) : super(children: [for (final cell in cells) _CellSlot(cell: cell)]);

  final Listenable motion;
  final double Function() height;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMotionStack(motion, height);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMotionStack renderObject,
  ) {
    renderObject
      ..motion = motion
      ..height = height
      ..markNeedsLayout();
  }
}

class _RenderMotionStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CellParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CellParentData>
    implements FadesChildren {
  _RenderMotionStack(this._motion, this.height);

  Listenable _motion;
  double Function() height;

  set motion(Listenable value) {
    if (_motion == value) {
      return;
    }
    if (attached) {
      _motion.removeListener(markNeedsLayout);
      value.addListener(markNeedsLayout);
    }
    _motion = value;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _motion.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CellParentData) {
      child.parentData = _CellParentData();
    }
  }

  @override
  double opacityOf(RenderObject child) =>
      (child.parentData! as _CellParentData).cell!.opacity;

  @override
  bool get isRepaintBoundary => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.maxWidth, height()));

  @override
  void performLayout() {
    size = constraints.constrain(Size(constraints.maxWidth, height()));
    var child = firstChild;
    while (child != null) {
      final data = child.parentData! as _CellParentData;
      final visual = data.cell!.visual;
      child.layout(BoxConstraints.tight(visual.size));
      data.offset = visual.topLeft;
      child = data.nextSibling;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    var child = firstChild;
    while (child != null) {
      final data = child.parentData! as _CellParentData;
      final opacity = data.cell!.opacity;
      if (opacity > 0) {
        final current = child;
        final at = offset + data.offset;
        if (opacity == 1) {
          context.paintChild(current, at);
        } else {
          // Coming and going, a cell also grows a little into its place.
          final scale = 0.94 + 0.06 * opacity;
          final center = current.size.center(Offset.zero);
          final transform = Matrix4.identity()
            ..translateByDouble(center.dx, center.dy, 0, 1)
            ..scaleByDouble(scale, scale, 1, 1)
            ..translateByDouble(-center.dx, -center.dy, 0, 1);
          context.pushOpacity(
            Offset.zero,
            (opacity * 255).round(),
            (context, _) => context.pushTransform(
              true,
              at,
              transform,
              (context, offset) => context.paintChild(current, offset),
            ),
          );
        }
      }
      child = data.nextSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    var child = lastChild;
    while (child != null) {
      final data = child.parentData! as _CellParentData;
      final current = child;
      if (!data.cell!.leaving &&
          result.addWithPaintOffset(
            offset: data.offset,
            position: position,
            hitTest: (result, position) =>
                current.hitTest(result, position: position),
          )) {
        return true;
      }
      child = data.previousSibling;
    }
    return false;
  }
}

/// Runs the springs of a set of cells and tells the render object to lay out.
class _MotionField extends ChangeNotifier {
  _MotionField(TickerProvider vsync, this.onSettled) {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  final VoidCallback onSettled;
  final _clock = StepClock();
  final cells = <Object, MotionCell>{};
  final _extent = SpringScalar();
  double _height = 0;

  double get height => math.max(0, _height + _extent.x);
  bool get isMoving => _ticker.isActive;

  void setHeight(double value, {required bool animate}) {
    if (animate) {
      _extent.x += _height - value;
    }
    _height = value;
  }

  void stop() {
    for (final cell in cells.values) {
      cell.stop();
    }
    _extent.stop();
  }

  void wake() {
    if (_ticker.isActive ||
        (_extent.isAtRest && cells.values.every((cell) => cell.isAtRest))) {
      return;
    }
    _clock.reset();
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    var moving = _extent.step(dt, Springs.size, epsilon: 0.2);
    var gone = false;
    for (final cell in cells.values) {
      moving = cell.step(dt) || moving;
      gone = gone || (cell.leaving && cell.fade.isAtRest);
    }
    notifyListeners();
    if (!moving) {
      _ticker.stop();
    }
    if (gone || !moving) {
      onSettled();
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

class FlowItem {
  const FlowItem({required this.key, required this.child});

  final Object key;
  final Widget child;
}

typedef FlowResult = ({double height, List<Rect> rects});

/// Places [items] by [layout] and springs every one of them to its new place
/// when their order, their number or [structure] changes. A plain change of
/// width is followed at once, so a dragged window edge has nothing lagging.
class MotionFlow extends StatefulWidget {
  const MotionFlow({
    super.key,
    required this.items,
    required this.layout,
    this.structure,
  });

  final List<FlowItem> items;
  final FlowResult Function(double width) layout;

  /// What a different arrangement differs by, such as the column count.
  final Object? structure;

  @override
  State<MotionFlow> createState() => _MotionFlowState();
}

class _MotionFlowState extends State<MotionFlow>
    with SingleTickerProviderStateMixin {
  late final _field = _MotionField(this, _dropGone);
  Object? _structure;
  List<Object>? _keys;
  double? _width;
  FlowResult Function(double width)? _layout;

  void _dropGone() {
    final before = _field.cells.length;
    _field.cells.removeWhere((_, cell) => cell.leaving && cell.fade.isAtRest);
    if (before != _field.cells.length) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _arrange(double width) {
    final result = widget.layout(width);
    final keys = [for (final item in widget.items) item.key];
    final first = _keys == null;
    final still = MediaQuery.disableAnimationsOf(context);
    // A window that was maximized or restored jumps; its cards should not.
    final leap = _width != null && (width - _width!).abs() > 96;
    final animate =
        !first &&
        !still &&
        (leap || _structure != widget.structure || !listEquals(_keys, keys));
    if (animate && !leap) {
      // The width is followed at once here too, in the arrangement from
      // before, or the far edge would lurch as the new one begins.
      final before = _layout!(width);
      for (final (index, key) in _keys!.indexed) {
        _field.cells[key]?.rect = before.rects[index];
      }
    }
    _structure = widget.structure;
    _keys = keys;
    _width = width;
    _layout = widget.layout;
    final present = keys.toSet();
    for (final cell in _field.cells.values) {
      if (!present.contains(cell.key)) {
        cell.leave();
        if (still) {
          cell.stop();
        }
      }
    }
    for (final (index, item) in widget.items.indexed) {
      final rect = result.rects[index];
      final cell = _field.cells[item.key];
      if (cell == null) {
        final entering = MotionCell(item.key, rect, item.child);
        if (animate) {
          entering.fade.x = -1;
        }
        _field.cells[item.key] = entering;
        continue;
      }
      cell
        ..child = item.child
        ..enter();
      if (animate || leap) {
        cell.moveTo(rect);
      } else {
        cell.rect = rect;
      }
      if (still) {
        cell.stop();
      }
    }
    _field.setHeight(result.height, animate: animate);
    _field.wake();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _arrange(constraints.maxWidth);
        final leaving = _field.cells.values.where((cell) => cell.leaving);
        return _MotionStackBox(
          motion: _field,
          height: () => _field.height,
          cells: [
            ...leaving,
            for (final item in widget.items) _field.cells[item.key]!,
          ],
        );
      },
    );
  }
}

/// How a [MotionGrid] arranges its cells: every row as tall as the others.
@immutable
class GridSpec {
  const GridSpec({
    required this.columns,
    required this.itemHeight,
    this.gap = 0,
    this.rowGap = 0,
    this.padding = EdgeInsets.zero,
  });

  final int columns;
  final double itemHeight;
  final double gap;
  final double rowGap;
  final EdgeInsets padding;

  double get rowExtent => itemHeight + rowGap;

  Rect rectOf(int index, double width) {
    final column = index % columns;
    final row = index ~/ columns;
    final cell = (width - padding.horizontal - gap * (columns - 1)) / columns;
    return Rect.fromLTWH(
      padding.left + column * (cell + gap),
      padding.top + row * rowExtent,
      cell,
      itemHeight,
    );
  }

  double heightOf(int count) {
    final rows = (count + columns - 1) ~/ columns;
    return padding.vertical +
        (rows == 0 ? 0 : rows * itemHeight + (rows - 1) * rowGap);
  }

  @override
  bool operator ==(Object other) =>
      other is GridSpec &&
      other.columns == columns &&
      other.itemHeight == itemHeight &&
      other.gap == gap &&
      other.rowGap == rowGap &&
      other.padding == padding;

  @override
  int get hashCode => Object.hash(columns, itemHeight, gap, rowGap, padding);
}

/// A scrolling grid that builds only the cells in view and springs them to
/// their new places when the items, their order or the arrangement change.
class MotionGrid<T> extends StatefulWidget {
  const MotionGrid({
    super.key,
    required this.items,
    required this.keyOf,
    required this.specOf,
    required this.builder,
    this.structure,
    this.controller,
    this.revision,
  });

  final List<T> items;
  final Object Function(T item) keyOf;
  final GridSpec Function(double width) specOf;
  final Widget Function(BuildContext context, T item, int index) builder;

  /// The arrangement beyond [GridSpec.columns], such as grid or list.
  final Object? structure;
  final ScrollController? controller;

  /// Cells are kept between builds until this changes.
  final Object? revision;

  @override
  State<MotionGrid<T>> createState() => _MotionGridState<T>();
}

class _MotionGridState<T> extends State<MotionGrid<T>>
    with SingleTickerProviderStateMixin {
  static const _cache = 240.0;

  late final _field = _MotionField(this, _handleSettled);
  ScrollController? _ownController;
  late ScrollController _controller;
  final _built =
      <Object, ({T item, int index, Object? revision, Widget child})>{};

  List<T>? _items;
  Map<Object, int> _indexes = const {};
  GridSpec? _spec;
  Object? _structure;
  double _width = 0;
  double _viewport = 0;
  (int, int) _window = (0, 0);

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? (_ownController = ScrollController());
    _controller.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(MotionGrid<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.removeListener(_handleScroll);
      _ownController?.dispose();
      _ownController = null;
      _controller = widget.controller ?? (_ownController = ScrollController());
      _controller.addListener(_handleScroll);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleScroll);
    _ownController?.dispose();
    _field.dispose();
    super.dispose();
  }

  double get _offset => _controller.hasClients ? _controller.offset : 0;

  (int, int) _windowAt(double offset) {
    final spec = _spec!;
    final count = _items!.length;
    final top = offset - _cache - spec.padding.top;
    final bottom = offset + _viewport + _cache - spec.padding.top;
    final first = math.max(0, (top / spec.rowExtent).floor()) * spec.columns;
    final last =
        (math.max(0, (bottom / spec.rowExtent).ceil()) + 1) * spec.columns;
    return (math.min(first, count), math.min(last, count));
  }

  void _handleScroll() {
    if (_spec != null && _windowAt(_offset) != _window) {
      setState(() {});
    }
  }

  void _handleSettled() {
    if (mounted) {
      setState(() {});
    }
  }

  void _arrange(double width, double viewport) {
    final items = widget.items;
    final spec = widget.specOf(width);
    final previousSpec = _spec;
    final previousItems = _items;
    final previousIndexes = _indexes;
    final previousWidth = _width;
    final still = MediaQuery.disableAnimationsOf(context);
    final sameItems = identical(previousItems, items);
    final indexes = sameItems
        ? previousIndexes
        : {
            for (final (index, item) in items.indexed)
              widget.keyOf(item): index,
          };
    final reordered = !sameItems && !mapEquals(previousIndexes, indexes);
    final rearranged =
        previousSpec != null &&
        (previousSpec.columns != spec.columns ||
            previousSpec.itemHeight != spec.itemHeight ||
            _structure != widget.structure);
    final leap = previousSpec != null && (previousWidth - width).abs() > 96;
    // A first change of columns must start at the last visible rectangles.
    // In flight, keep tracking the panel width as the sidebar moves, or the
    // whole grid would inherit its lateral motion for one frame.
    final followWidth =
        !leap && (previousSpec?.columns == spec.columns || _field.isMoving);
    final animate =
        previousSpec != null && !still && (reordered || rearranged || leap);

    _spec = spec;
    _items = items;
    _indexes = indexes;
    _structure = widget.structure;
    _width = width;
    _viewport = viewport;

    // A new set of results starts from the top and a new arrangement keeps
    // the first cell in view; what is on screen stays put and then travels.
    var shift = 0.0;
    if (animate && _controller.hasClients) {
      final before = _controller.offset;
      final limit = math.max(0.0, spec.heightOf(items.length) - viewport);
      double after;
      if (reordered && !sameItems && previousIndexes.length != indexes.length) {
        after = 0;
      } else if (rearranged && before > 0) {
        final row = (before / previousSpec.rowExtent).floor();
        final anchor = row * previousSpec.columns;
        after = spec.rectOf(anchor, width).top - spec.padding.top;
      } else {
        after = before;
      }
      after = after.clamp(0.0, limit).toDouble();
      if (after != before) {
        shift = after - before;
        _controller.position.correctPixels(after);
        final position = _controller.position;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && position.hasPixels) {
            position.didUpdateScrollPositionBy(0);
          }
        });
      }
    }

    final offset = _offset;
    _window = _windowAt(offset);
    final (first, last) = _window;
    final edges = (offset - 80, offset + viewport + 80);
    final wanted = <Object>{};
    for (var index = first; index < last; index++) {
      final item = items[index];
      final key = widget.keyOf(item);
      wanted.add(key);
      final rect = spec.rectOf(index, width);
      final child = _childOf(key, item, index);
      final cell = _field.cells[key];
      if (cell != null) {
        cell
          ..child = child
          ..enter();
        if (animate) {
          if (previousIndexes[key] case final from? when followWidth) {
            final old = previousSpec.rectOf(from, width);
            cell.rect = Rect.fromLTWH(
              old.left,
              cell.rect.top,
              old.width,
              cell.rect.height,
            );
          }
          cell.moveTo(rect);
          cell.y.x += shift;
        } else {
          cell.rect = rect;
        }
      } else {
        final entering = MotionCell(key, rect, child);
        if (animate) {
          final from = previousIndexes[key];
          if (from == null) {
            entering.fade.x = -1;
          } else {
            // Out of view until now: it comes in over the nearer edge.
            final old = previousSpec
                .rectOf(from, previousWidth)
                .shift(Offset(0, shift));
            final top = old.top < rect.top
                ? math.max(old.top, edges.$1 - rect.height)
                : math.min(old.top, edges.$2);
            entering.y.x = top - rect.top;
            entering.x.x = old.left - rect.left;
            entering.width.x = old.width - rect.width;
            entering.height.x = old.height - rect.height;
          }
        }
        _field.cells[key] = entering;
      }
      if (still) {
        _field.cells[key]!.stop();
      }
    }
    _field.cells.removeWhere((key, cell) {
      if (wanted.contains(key)) {
        return false;
      }
      final index = indexes[key];
      if (index == null) {
        if (still || previousSpec == null) {
          return true;
        }
        cell.leave();
        if (animate) {
          cell.y.x += shift;
        }
        return cell.fade.isAtRest;
      }
      // It belongs out of view now: it leaves over the nearer edge.
      final own = spec.rectOf(index, width);
      final top = index < first
          ? math.max(own.top, edges.$1 - own.height)
          : math.min(own.top, edges.$2);
      final rect = Rect.fromLTWH(own.left, top, own.width, own.height);
      if (!animate) {
        cell.rect = rect;
        return cell.isAtRest;
      }
      cell
        ..enter()
        ..moveTo(rect);
      cell.y.x += shift;
      return false;
    });
    _built.removeWhere((key, _) => !_field.cells.containsKey(key));
    // The scroll extent follows the target at once: the offset was already
    // brought into it above.
    _field.setHeight(spec.heightOf(items.length), animate: false);
    _field.wake();
  }

  Widget _childOf(Object key, T item, int index) {
    final kept = _built[key];
    if (kept != null &&
        identical(kept.item, item) &&
        kept.revision == widget.revision) {
      return kept.child;
    }
    final child = RepaintBoundary(child: widget.builder(context, item, index));
    _built[key] = (
      item: item,
      index: index,
      revision: widget.revision,
      child: child,
    );
    return child;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _arrange(constraints.maxWidth, constraints.maxHeight);
        final (first, last) = _window;
        final shown = <Object>{};
        final cells = <MotionCell>[];
        for (var index = first; index < last; index++) {
          final cell = _field.cells[widget.keyOf(widget.items[index])]!;
          shown.add(cell.key);
          cells.add(cell);
        }
        return SingleChildScrollView(
          controller: _controller,
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: _MotionStackBox(
              motion: _field,
              height: () => _field.height,
              cells: [
                for (final cell in _field.cells.values)
                  if (!shown.contains(cell.key)) cell,
                ...cells,
              ],
            ),
          ),
        );
      },
    );
  }
}
