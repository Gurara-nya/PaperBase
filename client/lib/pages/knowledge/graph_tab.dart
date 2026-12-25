import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/plate.dart';
import 'graph_model.dart';

/// Concepts, their links and the papers behind them as a net that can be
/// pulled about. The concepts tab lists the same.
class GraphTab extends ConsumerStatefulWidget {
  const GraphTab({super.key, required this.onNode});

  final ValueChanged<KnowledgeFocus?> onNode;

  @override
  ConsumerState<GraphTab> createState() => _GraphTabState();
}

/// What the view keeps in sight until somebody moves it.
enum _Follow { all, picked, nothing }

class _GraphTabState extends ConsumerState<GraphTab>
    with SingleTickerProviderStateMixin {
  static const _least = 0.3;
  static const _most = 3.0;

  /// Above the net, and below it for the controls.
  static const _above = 16.0;
  static const _below = 72.0;

  late final Ticker _ticker = createTicker(_tick);
  final _clock = StepClock();
  final _model = GraphModel();
  final _frame = ValueNotifier(0);
  final _labels = _Labels();

  /// Where the view is going; the scalars hold how far it still is from there.
  /// Scale and offset share one spring, so what is under the pointer stays
  /// under it through a zoom.
  double _scale = 1;
  Offset _offset = Offset.zero;
  final _scaleLeft = SpringScalar();
  final _dx = SpringScalar();
  final _dy = SpringScalar();

  var _follow = _Follow.all;
  var _showsPapers = true;
  Size _size = Size.zero;

  /// How far the page's bar reaches over the net, and the dock from below.
  double _covered = 0;
  double _foot = 0;

  /// The first layout is found before it is drawn.
  var _unsettled = false;
  GraphNode? _held;
  String? _hovered;
  double _gestureScale = 1;
  ({KnowledgeFocus? focus, Object? base, bool papers})? _shown;

  double get _nowScale => _scale + _scaleLeft.x;

  Offset get _nowOffset => _offset + Offset(_dx.x, _dy.x);

  /// What the net fills while the view follows it.
  Size get _room => Size(
    math.max(120, _size.width - 56),
    math.max(120, _size.height - _covered - _foot - _above - _below),
  );

  /// Marks grow slower than distances, so a close look spreads the net out.
  double get _grow => math.sqrt(_nowScale.clamp(0.2, 4.0));

  String? get _picked {
    final focus = ref.read(knowledgeFocusProvider);
    return focus == null
        ? null
        : focus.isPaper
        ? GraphModel.paperKey(focus.id)
        : GraphModel.conceptKey(focus.id);
  }

  Offset get _middle =>
      Offset(_size.width / 2, (_size.height + _covered - _foot) / 2);

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    _labels.dispose();
    super.dispose();
  }

  void _wake() {
    if (!_ticker.isActive) {
      _clock.reset();
      unawaited(_ticker.start());
    }
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    final picked = _picked;
    final center = _model.nodes[_hovered] ?? _model.nodes[picked];
    _giveNames(center);
    var moving = _model.step(
      dt,
      center == null ? null : {center.id, ...center.near},
      picked,
    );
    if (_model.heat > 0) {
      _fit();
    }
    const spring = SpringSpec(210, 1);
    moving = _scaleLeft.step(dt, spring, epsilon: 0.0005) || moving;
    moving = _dx.step(dt, spring) || moving;
    moving = _dy.step(dt, spring) || moving;
    if (!moving) {
      _ticker.stop();
    }
    _frame.value++;
  }

  /// Aims the view elsewhere from where it is now.
  void _aim(double scale, Offset offset) {
    _scaleLeft.x += _scale - scale;
    _dx.x += _offset.dx - offset.dx;
    _dy.x += _offset.dy - offset.dy;
    _scale = scale;
    _offset = offset;
    _wake();
  }

  void _fit() {
    if (_follow == _Follow.nothing || _size.isEmpty) {
      return;
    }
    final box = _model.boundsOf(_follow == _Follow.picked ? _picked : null);
    if (box.isEmpty) {
      return;
    }
    final room = _room;
    final scale = math
        .min(room.width / box.width, room.height / box.height)
        .clamp(_least, 1.35);
    _aim(
      scale,
      -box.center * scale + Offset(0, (_covered + _above - _foot - _below) / 2),
    );
  }

  /// Decides which names are drawn. Where two would meet, the one that less is
  /// said about gives way; what is lit goes first.
  void _giveNames(GraphNode? center) {
    final middle = _size.center(Offset.zero) + _nowOffset;
    final (scale, grow) = (_nowScale, _grow);
    final near = center?.near;
    bool isLit(GraphNode node) =>
        near == null || node == center || near.contains(node.id);
    final order = [
      for (final node in _model.nodes.values)
        if (!node.leaving) node,
    ];
    final discs = [
      for (final node in order)
        (
          node,
          Rect.fromCircle(
            center: middle + node.at * scale,
            radius: node.radius * grow,
          ),
        ),
    ];
    int rank(GraphNode node) =>
        (node == center ? 4000 : 0) +
        (isLit(node) ? 2000 : 0) +
        (node.isPaper ? 0 : 1000) +
        math.min(node.weight, 900);
    order.sort((a, b) => rank(b).compareTo(rank(a)));
    final taken = <Rect>[];
    bool claim(Rect box, bool has, bool Function(GraphNode) isInWay) {
      // What is there stays until it is really in the way.
      final asked = box.inflate(has ? -3 : 2);
      if (taken.any(asked.overlaps) ||
          discs.any((disc) => disc.$2.overlaps(asked) && isInWay(disc.$1))) {
        return false;
      }
      taken.add(box);
      return true;
    }

    for (final node in order) {
      final size = _labels.sizeOf(node.label, small: node.isPaper);
      final at = middle + node.at * scale;
      final top = at.dy + node.radius * grow + (node.isPaper ? 3 : 4);
      node.hasRoom = claim(
        Rect.fromLTWH(at.dx - size.width / 2, top, size.width, size.height),
        node.hasRoom,
        (other) => other != node && (isLit(other) || !isLit(node)),
      );
    }
    for (final edge in _model.edges) {
      if (edge.label.isEmpty) {
        continue;
      }
      final isNear = near != null && (edge.a == center || edge.b == center);
      final size = _labels.sizeOf(edge.label, small: true);
      final at = middle + Offset.lerp(edge.a.at, edge.b.at, 0.5)! * scale;
      edge.hasRoom =
          (isNear || (near == null && scale > 1.45)) &&
          claim(
            Rect.fromCenter(center: at, width: size.width, height: size.height),
            edge.hasRoom,
            isLit,
          );
    }
  }

  void _zoomAt(Offset place, double factor) {
    _follow = _Follow.nothing;
    final scale = (_scale * factor).clamp(_least, _most);
    final from = place - _size.center(Offset.zero);
    _aim(scale, from - (from - _offset) * (scale / _scale));
  }

  Offset _toNet(Offset place) =>
      (place - _size.center(Offset.zero) - _nowOffset) / _nowScale;

  GraphNode? _nodeAt(Offset place) =>
      _model.nodeAt(_toNet(place), 12 / _nowScale);

  void _handleTap(TapUpDetails details) {
    final node = _nodeAt(details.localPosition);
    final focus = ref.read(knowledgeFocusProvider);
    if (node == null) {
      widget.onNode(null);
      return;
    }
    final next = (
      isPaper: node.isPaper,
      id: node.id.substring(node.id.indexOf('/') + 1),
    );
    widget.onNode(next == focus ? null : next);
  }

  void _handleStart(ScaleStartDetails details) {
    _gestureScale = 1;
    if (details.pointerCount == 1) {
      _held = _nodeAt(details.localFocalPoint)?..held = true;
    }
    if (_held != null) {
      _model.warm(0.35);
      _wake();
    }
  }

  void _handleUpdate(ScaleUpdateDetails details) {
    final held = _held;
    if (held != null) {
      held.at += details.focalPointDelta / _nowScale;
      _model.warm(0.35);
      _wake();
      return;
    }
    _follow = _Follow.nothing;
    // The hand moves the view itself, without the spring in between.
    _offset += details.focalPointDelta;
    if (details.scale != _gestureScale) {
      final factor = details.scale / _gestureScale;
      _gestureScale = details.scale;
      final scale = (_scale * factor).clamp(_least, _most);
      final from = details.localFocalPoint - _size.center(Offset.zero);
      _offset = from - (from - _offset) * (scale / _scale);
      _scale = scale;
    }
    _wake();
  }

  void _handleEnd(ScaleEndDetails details) {
    final held = _held;
    if (held != null) {
      held.held = false;
      _held = null;
      _model.warm(0.3);
      _wake();
      return;
    }
    final speed = details.velocity.pixelsPerSecond;
    if (speed.distance > 60) {
      _aim(_scale, _offset + speed * 0.16);
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = ref.watch(knowledgeProvider);
    final papers = ref.watch(libraryProvider.select((state) => state.papers));
    final focus = ref.watch(knowledgeFocusProvider);
    final now = (focus: focus, base: base as Object?, papers: _showsPapers);
    final turns = _shown != null && _shown?.focus != focus;
    if (_shown?.base != base ||
        _shown?.papers != _showsPapers ||
        (turns && _model.isLarge)) {
      final first = _shown == null;
      _model.update(base, papers, showsPapers: _showsPapers, focus: focus);
      _unsettled = first;
    }
    if (_shown != now) {
      _shown = now;
      _wake();
    }
    if (turns) {
      _follow = focus == null
          ? (_follow == _Follow.picked ? _Follow.all : _follow)
          : _Follow.picked;
      _fit();
    }
    return StateSwap(
      state: base.concepts.isEmpty,
      child: base.concepts.isEmpty
          ? const EmptyState(
              clearsBar: true,
              glyph: PaperGlyphs.graph,
              title: '还没有图谱',
              detail: '论文整理完成后，概念之间、概念和论文之间的联系会画在这里',
            )
          : _net(context, base),
    );
  }

  Widget _net(BuildContext context, KnowledgeBase base) {
    final colorScheme = context.colorScheme;
    _labels.use(
      AppTextStyle.caption1.of(context, emphasized: true),
      AppTextStyle.caption2.of(context),
      MediaQuery.textScalerOf(context),
      SurfaceLevel.page.colorOf(colorScheme),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final covered = context.appBarInset;
        final foot = context.bottomInset;
        if (_size != constraints.biggest ||
            _covered != covered ||
            _foot != foot) {
          final first = _size.isEmpty || _unsettled;
          _size = constraints.biggest;
          _covered = covered;
          _foot = foot;
          // The net keeps its form while the pane of what is picked takes some
          // of the width.
          if (first || ref.read(knowledgeFocusProvider) == null) {
            _model.fill(_room);
          }
          if (_unsettled) {
            _unsettled = false;
            _model.settle();
          }
          _wake();
          _fit();
          if (first) {
            _scaleLeft.stop();
            _dx.stop();
            _dy.stop();
          }
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            Semantics(
              label: '概念图谱，${base.concepts.length} 个概念。同样的内容在“概念”分页里有列表',
              child: MouseRegion(
                cursor: _hovered == null
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.click,
                onHover: (event) {
                  final id = _nodeAt(event.localPosition)?.id;
                  if (id != _hovered) {
                    setState(() => _hovered = id);
                    _wake();
                  }
                },
                onExit: (_) {
                  if (_hovered != null) {
                    setState(() => _hovered = null);
                    _wake();
                  }
                },
                child: Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent) {
                      _zoomAt(
                        event.localPosition,
                        math.exp(-event.scrollDelta.dy / 420),
                      );
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _handleTap,
                    onScaleStart: _handleStart,
                    onScaleUpdate: _handleUpdate,
                    onScaleEnd: _handleEnd,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _GraphPainter(
                          state: this,
                          colorScheme: colorScheme,
                          repaint: _frame,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: foot + 16,
              child: Center(child: _controls(context)),
            ),
          ],
        );
      },
    );
  }

  Widget _controls(BuildContext context) {
    final colorScheme = context.colorScheme;
    final style = AppTextStyle.footnote.of(context, emphasized: true);
    Widget button(Glyph glyph, String tooltip, VoidCallback onPressed) =>
        Tooltip(
          message: tooltip,
          child: PressSurface(
            fill: Colors.transparent,
            shape: AppShape.circle,
            onPressed: onPressed,
            child: SizedBox.square(
              dimension: 34,
              child: Center(child: GlyphIcon(glyph, size: 18)),
            ),
          ),
        );
    return Plate(
      padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(
              color: colorScheme.primary,
              shape: BoxShape.circle,
            ),
          ),
          Text('概念', style: style),
          const SizedBox(width: 4),
          Tooltip(
            message: _model.isLarge ? '点一个概念，谈到它的论文会出现在它周围' : '显示论文',
            child: PressSurface(
              fill: Colors.transparent,
              shape: AppShape.full,
              onPressed: () => setState(() {
                _showsPapers = !_showsPapers;
                if (_follow == _Follow.nothing) {
                  _follow = _Follow.all;
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                child: AnimatedOpacity(
                  duration: context.motionDuration(midDuration),
                  opacity: _showsPapers ? 1 : 0.45,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Container(
                        width: 11,
                        height: 11,
                        decoration: ShapeDecoration(
                          color: SurfaceLevel.inset.colorOf(colorScheme),
                          shape: AppShape.all(3).copyWith(
                            side: BorderSide(
                              color: colorScheme.onSurfaceVariant,
                              width: 1.4,
                            ),
                          ),
                        ),
                      ),
                      Text(_model.isLarge ? '相关论文' : '论文', style: style),
                      ChangingGlyph(
                        _showsPapers ? AppGlyphs.eye : AppGlyphs.eyeOff,
                        size: 15,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Container(width: 1, height: 16, color: colorScheme.outlineVariant),
          button(PaperGlyphs.zoomOut, '缩小', () => _zoomAt(_middle, 1 / 1.3)),
          button(PaperGlyphs.zoomIn, '放大', () => _zoomAt(_middle, 1.3)),
          button(AppGlyphs.locate, '看全图', () {
            _follow = _Follow.all;
            _fit();
          }),
        ],
      ),
    );
  }
}

/// Laid out labels, kept by text, size and how strongly they show.
class _Labels {
  static const _steps = 10;

  final _kept = <(String, bool, Color, int), TextPainter>{};
  TextStyle? _concept;
  TextStyle? _small;
  TextScaler _scaler = TextScaler.noScaling;
  Color _ground = Colors.transparent;

  void use(
    TextStyle concept,
    TextStyle small,
    TextScaler scaler,
    Color ground,
  ) {
    if (concept != _concept ||
        small != _small ||
        scaler != _scaler ||
        ground != _ground) {
      dispose();
      _concept = concept;
      _small = small;
      _scaler = scaler;
      _ground = ground;
    }
  }

  TextPainter? of(
    String text,
    Color color,
    double strength, {
    required bool small,
  }) {
    final step = (strength.clamp(0.0, 1.0) * _steps).round();
    if (step == 0 || text.isEmpty) {
      return null;
    }
    if (_kept.length > 1600) {
      dispose();
    }
    return _kept.putIfAbsent(
      (text, small, color, step),
      () => TextPainter(
        text: TextSpan(
          text: text,
          style: (small ? _small : _concept)!.copyWith(
            color: color.withValues(alpha: color.a * step / _steps),
            // Keeps the lines behind it from running through the letters.
            shadows: [
              for (var i = 0; i < 4; i++)
                Shadow(
                  color: _ground.withValues(alpha: step / _steps),
                  blurRadius: 3,
                ),
            ],
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: _scaler,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 170),
    );
  }

  final _sizes = <(String, bool), Size>{};

  Size sizeOf(String text, {required bool small}) =>
      _sizes.putIfAbsent((text, small), () {
        final painter = TextPainter(
          text: TextSpan(text: text, style: small ? _small : _concept),
          textDirection: TextDirection.ltr,
          textScaler: _scaler,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: 170);
        final size = painter.size;
        painter.dispose();
        return size;
      });

  void dispose() {
    for (final painter in _kept.values) {
      painter.dispose();
    }
    _kept.clear();
    _sizes.clear();
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter({
    required this.state,
    required this.colorScheme,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final _GraphTabState state;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    final model = state._model;
    final scale = state._nowScale;
    final middle = size.center(Offset.zero) + state._nowOffset;
    Offset place(GraphNode node) => middle + node.at * scale;
    final grow = state._grow;
    final focused = model.nodes.values.any((node) => node.emphasis < 0.5);
    canvas.clipRect(Offset.zero & size);

    for (final edge in model.edges) {
      final strength = math.min(edge.a.emphasis, edge.b.emphasis);
      final presence = math.min(edge.a.presence, edge.b.presence);
      if (presence <= 0.01) {
        continue;
      }
      final from = place(edge.a);
      final to = place(edge.b);
      final lit = focused ? strength : 0.0;
      final concepts = !edge.a.isPaper && !edge.b.isPaper;
      final color = Color.lerp(
        colorScheme.onSurfaceVariant.withValues(alpha: concepts ? 0.42 : 0.2),
        colorScheme.primary.withValues(alpha: 0.75),
        lit,
      )!;
      canvas.drawLine(
        from,
        Offset.lerp(from, to, presence)!,
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth =
              (concepts ? 1.8 : 1.0 + 0.45 * (edge.weight - 1)) + 0.6 * lit
          ..color = color.withValues(
            alpha: color.a * presence * (0.16 + 0.84 * strength),
          ),
      );
      if (edge.label.isNotEmpty) {
        final shown = presence * strength * edge.named;
        final label = state._labels.of(
          edge.label,
          colorScheme.onSurfaceVariant,
          shown,
          small: true,
        );
        if (label != null) {
          final at = Offset.lerp(from, to, 0.5)!;
          label.paint(canvas, at - Offset(label.width / 2, label.height / 2));
        }
      }
    }

    // Concepts over papers, the picked one over all.
    final order = model.nodes.values.toList()
      ..sort((a, b) {
        final kind = (a.isPaper ? 0 : 1).compareTo(b.isPaper ? 0 : 1);
        return kind != 0 ? kind : a.pick.compareTo(b.pick);
      });
    for (final node in order) {
      if (node.presence <= 0.01) {
        continue;
      }
      final at = place(node);
      final radius =
          node.radius * grow * node.presence * (1 + 0.12 * node.pick);
      if (!(Offset.zero & size).inflate(80).contains(at)) {
        continue;
      }
      final strength = node.presence * (0.2 + 0.8 * node.emphasis);
      if (node.pick > 0.01) {
        canvas.drawCircle(
          at,
          radius + 7 * node.pick,
          Paint()
            ..color = colorScheme.primary.withValues(alpha: 0.2 * node.pick),
        );
      }
      if (node.isPaper) {
        final box = RRect.fromRectAndRadius(
          Rect.fromCenter(center: at, width: radius * 1.7, height: radius * 2),
          Radius.circular(radius * 0.4),
        );
        canvas
          ..drawRRect(
            box,
            Paint()..color = SurfaceLevel.page.colorOf(colorScheme),
          )
          ..drawRRect(
            box,
            Paint()
              ..color = Color.lerp(
                SurfaceLevel.inset.colorOf(colorScheme),
                colorScheme.primary,
                node.pick,
              )!.withValues(alpha: strength),
          )
          ..drawRRect(
            box,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5
              ..color = Color.lerp(
                colorScheme.onSurfaceVariant,
                colorScheme.primary,
                node.pick,
              )!.withValues(alpha: 0.85 * strength),
          );
      } else {
        canvas
          ..drawCircle(
            at,
            radius + 1.5,
            Paint()..color = SurfaceLevel.page.colorOf(colorScheme),
          )
          ..drawCircle(
            at,
            radius,
            Paint()..color = colorScheme.primary.withValues(alpha: strength),
          );
      }
      final shown =
          node.presence *
          node.named *
          (node.isPaper
              ? node.emphasis *
                    math.max(
                      focused ? 1.0 : 0.0,
                      ((scale - 1.0) / 0.25).clamp(0.0, 1.0),
                    )
              : 0.25 + 0.75 * node.emphasis);
      final label = state._labels.of(
        node.label,
        node.isPaper ? colorScheme.onSurfaceVariant : colorScheme.onSurface,
        shown,
        small: node.isPaper,
      );
      label?.paint(
        canvas,
        at + Offset(-label.width / 2, radius + (node.isPaper ? 3 : 4)),
      );
    }
  }

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) =>
      oldDelegate.colorScheme != colorScheme;
}
