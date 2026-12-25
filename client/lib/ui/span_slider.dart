// Ported from prism_ui 0.2.0 (https://pub.dev/packages/prism_ui), lib/slider.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'motion/spring.dart';

enum _End { start, end }

/// A stretch between two of a row of places, either end of which is dragged,
/// tapped to or moved with the arrow keys. An end pushed past the other takes
/// that one along.
class SpanSlider extends StatefulWidget {
  const SpanSlider({
    super.key,
    required this.last,
    required this.start,
    required this.end,
    required this.labelOf,
    required this.onChanged,
    this.margin = 0,
  }) : assert(last > 0),
       assert(0 <= start && start <= end && end <= last);

  /// The places go from 0 to this one.
  final int last;
  final int start;
  final int end;

  /// What a place stands for, for those who cannot see it.
  final String Function(int place) labelOf;
  final void Function(int start, int end) onChanged;

  /// Room on either side of the track, where a finger that means an end at the
  /// very edge still gets hold of it.
  final double margin;

  @override
  State<SpanSlider> createState() => _SpanSliderState();
}

class _SpanSliderState extends State<SpanSlider> with TickerProviderStateMixin {
  static const _pull = SpringSpec(900, 0.9);
  static const _handleWidth = 24.0;

  /// Where each end is drawn, from 0 to 1: it glides to its place.
  late final Map<_End, SpringValue> _shown;

  /// How far each is held, and how far the keys are on it.
  late final Map<_End, SpringValue> _held;
  late final Map<_End, SpringValue> _focused;

  /// Takes on the color of a choice once anything is left out.
  late final SpringValue _narrowed;

  /// The last place as drawn: when one joins, the others move closer.
  late final SpringValue _last;

  /// The end a finger has. None yet while both are under it.
  _End? _taken;

  int _placeOf(_End end) => end == _End.start ? widget.start : widget.end;

  double get _isNarrowed =>
      widget.start > 0 || widget.end < widget.last ? 1 : 0;

  Map<_End, SpringValue> _springs(double Function(_End end) from) => {
    for (final end in _End.values)
      end: SpringValue(vsync: this, value: from(end), spring: _pull),
  };

  @override
  void initState() {
    super.initState();
    _shown = _springs((end) => _placeOf(end) / widget.last);
    _held = _springs((_) => 0);
    _focused = _springs((_) => 0);
    _narrowed = SpringValue(vsync: this, value: _isNarrowed);
    _last = SpringValue(
      vsync: this,
      value: widget.last.toDouble(),
      spring: _pull,
    );
  }

  @override
  void didUpdateWidget(SpanSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final still = MediaQuery.disableAnimationsOf(context);
    void lead(SpringValue spring, double to) =>
        still ? spring.jumpTo(to) : spring.target = to;
    for (final end in _End.values) {
      lead(_shown[end]!, _placeOf(end) / widget.last);
    }
    lead(_narrowed, _isNarrowed);
    lead(_last, widget.last.toDouble());
  }

  @override
  void dispose() {
    for (final spring in [
      ..._shown.values,
      ..._held.values,
      ..._focused.values,
      _narrowed,
      _last,
    ]) {
      spring.dispose();
    }
    super.dispose();
  }

  void _put(_End end, int place) {
    final to = place.clamp(0, widget.last);
    final (first, last) = end == _End.start
        ? (to, math.max(to, widget.end))
        : (math.min(widget.start, to), to);
    if (first != widget.start || last != widget.end) {
      widget.onChanged(first, last);
    }
  }

  double _shareAt(double x, double width) =>
      ((x - _SpanPainter.inset) / (width - _SpanPainter.inset * 2)).clamp(
        0.0,
        1.0,
      );

  /// Holds the end nearer to [x], if there is a nearer one.
  void _grasp(double x, double width) {
    if (widget.start == widget.end) {
      return;
    }
    final share = _shareAt(x, width);
    final toStart = (share - widget.start / widget.last).abs();
    final toEnd = (share - widget.end / widget.last).abs();
    _hold(toStart <= toEnd ? _End.start : _End.end);
  }

  void _hold(_End end) {
    _taken = end;
    _held[end]!.target = 1;
  }

  void _take(double x, double width) {
    _grasp(x, width);
    _move(x, width);
  }

  /// A finger that comes to rest here may be about to scroll the page, so
  /// nothing changes before it goes sideways or is lifted.
  void _press(PointerDeviceKind? kind, double x, double width) {
    if (kind == PointerDeviceKind.mouse) {
      _take(x, width);
    } else {
      _grasp(x, width);
    }
  }

  void _move(double x, double width) {
    final place = (_shareAt(x, width) * widget.last).round();
    if (_taken == null) {
      // Both are in one place: the way it goes tells which was meant.
      if (place == widget.start) {
        return;
      }
      _hold(place < widget.start ? _End.start : _End.end);
    }
    _put(_taken!, place);
  }

  void _letGo() {
    if (_taken case final end?) {
      _held[end]!.target = 0;
      _taken = null;
    }
  }

  /// What the keys and those who cannot see it have of an [end].
  Widget _handle(_End end) {
    final place = _placeOf(end);
    String at(int place) => widget.labelOf(place.clamp(0, widget.last));
    void step(int by) => _put(end, place + by);
    return Semantics(
      container: true,
      slider: true,
      label: end == _End.start ? '从' : '到',
      value: at(place),
      increasedValue: at(place + 1),
      decreasedValue: at(place - 1),
      onIncrease: () => step(1),
      onDecrease: () => step(-1),
      child: FocusableActionDetector(
        onShowFocusHighlight: (shown) => _focused[end]!.target = shown ? 1 : 0,
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowRight): _StepIntent(1),
          SingleActivator(LogicalKeyboardKey.arrowLeft): _StepIntent(-1),
        },
        actions: {
          _StepIntent: CallbackAction<_StepIntent>(
            onInvoke: (intent) => step(intent.by),
          ),
        },
        child: const SizedBox.expand(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: SizedBox(
      width: double.infinity,
      height: _SpanPainter.thumbHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth - widget.margin * 2;
          final travel = width - _SpanPainter.inset * 2;
          double along(Offset position) => position.dx - widget.margin;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            dragStartBehavior: DragStartBehavior.down,
            onTapDown: (details) =>
                _press(details.kind, along(details.localPosition), width),
            onTapUp: (details) {
              _take(along(details.localPosition), width);
              _letGo();
            },
            onTapCancel: _letGo,
            onHorizontalDragStart: (details) =>
                _take(along(details.localPosition), width),
            onHorizontalDragUpdate: (details) =>
                _move(along(details.localPosition), width),
            onHorizontalDragEnd: (_) => _letGo(),
            onHorizontalDragCancel: _letGo,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.margin),
              child: Stack(
                // A ring around a thumb at the edge goes beyond it.
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _SpanPainter(
                          last: _last,
                          shown: _shown,
                          held: _held,
                          focused: _focused,
                          narrowed: _narrowed,
                          colors: context.colorScheme,
                        ),
                      ),
                    ),
                  ),
                  for (final end in _End.values)
                    Positioned(
                      left:
                          _SpanPainter.inset +
                          travel * _placeOf(end) / widget.last -
                          _handleWidth / 2,
                      top: 0,
                      bottom: 0,
                      width: _handleWidth,
                      child: _handle(end),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _StepIntent extends Intent {
  const _StepIntent(this.by);

  final int by;
}

class _SpanPainter extends CustomPainter {
  _SpanPainter({
    required this.last,
    required this.shown,
    required this.held,
    required this.focused,
    required this.narrowed,
    required this.colors,
  }) : super(
         repaint: Listenable.merge([
           ...shown.values,
           ...held.values,
           ...focused.values,
           narrowed,
           last,
         ]),
       );

  final SpringValue last;
  final Map<_End, SpringValue> shown;
  final Map<_End, SpringValue> held;
  final Map<_End, SpringValue> focused;
  final SpringValue narrowed;
  final ColorScheme colors;

  static const thumbHeight = 44.0;
  static const inset = _restWidth / 2;
  static const _trackHeight = 16.0;
  static const _restWidth = 4.0;
  static const _heldWidth = 2.0;
  static const _gap = 6.0;
  static const _outer = Radius.circular(_trackHeight / 2);
  static const _inner = Radius.circular(2);
  static const _tickRadius = 2.0;

  /// Closer than the first of these, ticks would run into a line. They are
  /// all there from the second on.
  static const _tickGaps = (8.0, 10.0);

  @override
  void paint(Canvas canvas, Size size) {
    final travel = size.width - inset * 2;
    double xOf(_End end) => inset + travel * shown[end]!.value.clamp(0.0, 1.0);
    double widthOf(_End end) =>
        _restWidth + (_heldWidth - _restWidth) * held[end]!.value;
    // As a chip has it: the color of a card, and the accent once chosen.
    final choice = narrowed.value.clamp(0.0, 1.0);
    Color color(Color open, Color narrowed) =>
        Color.lerp(open, narrowed, choice)!;
    final plain = SurfaceLevel.card.colorOf(colors);
    final tick = colors.onSurfaceVariant.withValues(alpha: 0.45);
    final (none, all) = _tickGaps;
    final gap = travel / last.value;
    final ticked = ((gap - none) / (all - none)).clamp(0.0, 1.0);
    final thumbColor = color(colors.onSurfaceVariant, colors.primary);
    final from = xOf(_End.start);
    final to = math.max(from, xOf(_End.end));
    final pieces = [
      (0.0, from - widthOf(_End.start) / 2 - _gap, false),
      (
        from + widthOf(_End.start) / 2 + _gap,
        to - widthOf(_End.end) / 2 - _gap,
        true,
      ),
      (to + widthOf(_End.end) / 2 + _gap, size.width, false),
    ];
    for (final (index, (left, right, within)) in pieces.indexed) {
      if (right <= left) {
        continue;
      }
      final startCorner = index == 0 ? _outer : _inner;
      final endCorner = index == pieces.length - 1 ? _outer : _inner;
      final piece = Rect.fromLTRB(
        left,
        (size.height - _trackHeight) / 2,
        right,
        (size.height + _trackHeight) / 2,
      );
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndCorners(
          piece,
          topLeft: startCorner,
          bottomLeft: startCorner,
          topRight: endCorner,
          bottomRight: endCorner,
        ),
        Paint()..color = within ? color(plain, colors.primary) : plain,
      );
      final ink = within ? color(tick, colors.onPrimary) : tick;
      canvas
        ..save()
        ..clipRect(piece);
      for (var place = 0; place <= last.value.ceil(); place++) {
        final x = inset + gap * place;
        if (x <= left - _tickRadius || x >= right + _tickRadius) {
          continue;
        }
        // The first and the last place are where the track ends.
        final toRim = math.min(x, size.width - x) / _restWidth;
        final shown = ticked * (toRim - 1).clamp(0.0, 1.0);
        if (shown > 0) {
          canvas.drawCircle(
            Offset(x, size.height / 2),
            _tickRadius,
            Paint()..color = ink.withValues(alpha: ink.a * shown),
          );
        }
      }
      canvas.restore();
    }
    for (final end in _End.values) {
      final thumb = Rect.fromCenter(
        center: Offset(end == _End.start ? from : to, size.height / 2),
        width: widthOf(end),
        height: thumbHeight,
      );
      canvas.drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          thumb,
          const Radius.circular(AppCorner.full),
        ),
        Paint()..color = thumbColor,
      );
      final focus = focused[end]!.value.clamp(0.0, 1.0);
      if (focus > 0) {
        final ring = focusRingSide(colors);
        canvas.drawRSuperellipse(
          RSuperellipse.fromRectAndRadius(
            thumb.inflate(1.5 + ring.width),
            const Radius.circular(AppCorner.full),
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = ring.width
            ..color = ring.color.withValues(alpha: ring.color.a * focus),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_SpanPainter oldDelegate) => oldDelegate.colors != colors;
}
