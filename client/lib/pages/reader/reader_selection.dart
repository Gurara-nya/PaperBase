import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../data/quotes.dart';
import '../../ui/ui.dart';
import 'located_text.dart';

typedef _Part = ({PdfPageText text, int from, int to});

/// What is picked of one page. Its two ends run along the lines to where they
/// are to be.
class _Stretch {
  _Stretch(this.text, this.from, this.to)
    : _lines = _linesOf[text] ??= TextLine.of(text, 0, text.charRects.length);

  static const _run = SpringSpec(1600, 1);
  static final _linesOf = Expando<List<TextLine>>();

  final PdfPageText text;
  final List<TextLine> _lines;
  int from;
  int to;
  var isLeaving = false;

  /// Both hold how far an end still is from where it goes.
  final _from = SpringScalar();
  final _to = SpringScalar();

  void go(int from, int to, {bool leaving = false}) {
    _from.x += this.from - from;
    _to.x += this.to - to;
    this.from = from;
    this.to = to;
    isLeaving = leaving;
  }

  bool step(double dt) {
    final a = _from.step(dt, _run);
    final b = _to.step(dt, _run);
    return a || b;
  }

  void paint(Canvas canvas, Rect Function(PdfRect) placeOf, Paint paint) {
    final from = this.from + _from.x;
    final to = this.to + _to.x;
    for (final line in _lines) {
      if (line.between(from, to) case final part?) {
        final at = placeOf(part);
        canvas.drawRRect(
          RRect.fromLTRBR(
            at.left - 1,
            at.top - at.height * 0.08,
            at.right + 1,
            at.bottom + at.height * 0.08,
            Radius.circular(at.height * 0.18),
          ),
          paint,
        );
      }
    }
  }
}

/// One selection, over a page or several.
class _Picked {
  final pages = <int, _Stretch>{};
  final _strength = SpringScalar(-1);
  var _leaving = false;

  double get strength => ((_leaving ? 0 : 1) + _strength.x).clamp(0.0, 1.0);

  void leave() {
    _leaving = true;
    _strength.x += 1;
  }

  bool meets(Map<int, _Part> parts) => parts.entries.any(
    (entry) => switch (pages[entry.key]) {
      final own? => entry.value.from <= own.to && entry.value.to >= own.from,
      null => false,
    },
  );

  /// Grows or shrinks to [parts], which are in the order of the pages. A page
  /// comes in and goes from the side the rest of the selection is on.
  void go(Map<int, _Part> parts) {
    final first = pages.isEmpty ? null : pages.keys.reduce(math.min);
    for (final MapEntry(key: page, value: part) in parts.entries) {
      final own = pages[page];
      if (own != null) {
        own.go(part.from, part.to);
      } else if (first == null) {
        pages[page] = _Stretch(part.text, part.from, part.to);
      } else {
        final edge = page > first ? 0 : part.text.charRects.length;
        pages[page] = _Stretch(part.text, edge, edge)..go(part.from, part.to);
      }
    }
    for (final MapEntry(key: page, value: own) in pages.entries) {
      if (!parts.containsKey(page)) {
        final edge = page > parts.keys.first ? 0 : own.text.charRects.length;
        own.go(edge, edge, leaving: true);
      }
    }
  }

  bool step(double dt) {
    var moves = _strength.step(dt, Springs.fade, epsilon: 0.004);
    pages.removeWhere((_, own) {
      final runs = own.step(dt);
      moves = runs || moves;
      return own.isLeaving && !runs;
    });
    return moves;
  }
}

/// A handle that hangs from an end of the selection for a finger to pull at.
class SelectionDrop {
  static const _glide = SpringSpec(900, 1);
  static const radius = 10.0;

  /// The line it hangs from, in the document, where the selection ends.
  Rect _line = Rect.zero;
  var _onRight = false;
  var _shown = false;

  /// All hold how far something still is from where it goes.
  final _x = SpringScalar();
  final _y = SpringScalar();
  final _turn = SpringScalar();
  final _size = SpringScalar();

  double get size => math.max(0, (_shown ? 1 : 0) + _size.x);

  /// Hangs to the left of its place at -1 and to the right of it at 1.
  double get side => (_onRight ? 1 : -1) + _turn.x;

  Offset get _target => _onRight ? _line.bottomRight : _line.bottomLeft;

  /// Where it hangs, in the document.
  Offset get at => _target + Offset(_x.x, _y.x);

  void _go(Rect line, {required bool onRight}) {
    final at = this.at;
    final side = this.side;
    final glides = size > 0;
    _line = line;
    _onRight = onRight;
    if (glides) {
      final way = at - _target;
      _x.x = way.dx;
      _y.x = way.dy;
      _turn.x = side - (onRight ? 1 : -1);
    } else {
      _x.stop();
      _y.stop();
      _turn.stop();
    }
  }

  void _show(bool shown) {
    if (shown != _shown) {
      _shown = shown;
      _size.x += shown ? -1 : 1;
    }
  }

  bool _step(double dt) {
    final a = _x.step(dt, _glide);
    final b = _y.step(dt, _glide);
    final c = _turn.step(dt, Springs.size, epsilon: 0.01);
    final d = _size.step(
      dt,
      _shown ? Springs.lively : Springs.fade,
      epsilon: 0.01,
    );
    return a || b || c || d;
  }
}

/// Paints the text that is picked, with handles for a finger and a lens over
/// the one it pulls at. The package's own come and go within a frame.
class ReaderSelection extends ChangeNotifier {
  ReaderSelection({
    required this.viewer,
    required this.texts,
    required this.wake,
  });

  final PdfViewerController viewer;

  final PageTexts texts;

  /// Asks for [step] on the coming frames.
  final VoidCallback wake;

  Color color = const Color(0xFF007AFF);

  _Picked? _own;
  final _leaving = <_Picked>[];

  /// The first and the last character, as page and place in its text.
  ((int, int), (int, int))? _ends;
  var _isWhole = true;

  var _start = SelectionDrop();
  var _end = SelectionDrop();
  final _dropped = <SelectionDrop>[];
  var _byTouch = false;

  Iterable<SelectionDrop> get drops => [..._dropped, _start, _end];

  /// Whether there are handles, which only a finger needs.
  bool get byTouch => _byTouch;

  set byTouch(bool value) {
    if (value != _byTouch) {
      _byTouch = value;
      _showDrops();
      wake();
    }
  }

  void _showDrops() {
    final shown = _byTouch && _own != null;
    _start._show(shown);
    _end._show(shown);
  }

  Map<int, _Part> _partsOf(PdfTextSelectionRange range) {
    final PdfTextSelectionRange(:start, :end) = range;
    final first = start.text.pageNumber;
    final last = end.text.pageNumber;
    if (first == last) {
      return {first: (text: start.text, from: start.index, to: end.index + 1)};
    }
    final parts = {
      first: (
        text: start.text,
        from: start.index,
        to: start.text.charRects.length,
      ),
    };
    for (var page = first + 1; page < last; page++) {
      if (texts[page] case final text?) {
        parts[page] = (text: text, from: 0, to: text.charRects.length);
      } else {
        _isWhole = false;
        unawaited(texts.of(page).then((_) => wake()));
      }
    }
    parts[last] = (text: end.text, from: 0, to: end.index + 1);
    return parts;
  }

  /// Takes over what the viewer has picked, which it tells of only later.
  void _sync() {
    final range = viewer.textSelectionDelegate.textSelectionPointRange;
    final ends = range == null
        ? null
        : (
            (range.start.text.pageNumber, range.start.index),
            (range.end.text.pageNumber, range.end.index),
          );
    if (ends == _ends && _isWhole) {
      return;
    }
    _ends = ends;
    _isWhole = true;
    final parts = range == null ? null : _partsOf(range);
    if (_own case final own? when parts == null || !own.meets(parts)) {
      _leaving.add(own..leave());
      _own = null;
      _dropped.addAll([_start.._show(false), _end.._show(false)]);
      _start = SelectionDrop();
      _end = SelectionDrop();
    }
    if (parts != null) {
      (_own ??= _Picked()).go(parts);
      _hang(range!);
      _showDrops();
    }
    _aim();
    wake();
  }

  void _hang(PdfTextSelectionRange range) {
    Rect lineOf(PdfTextSelectionPoint end) => viewer.calcRectForRectInsidePage(
      pageNumber: end.text.pageNumber,
      rect: end.text.charRects[end.index],
    );
    bool isLeftward(PdfTextSelectionPoint end) =>
        switch (end.text.getFragmentForTextIndex(end.index)?.direction) {
          PdfTextDirection.rtl || PdfTextDirection.vrtl => true,
          _ => false,
        };
    final from = lineOf(range.start);
    final to = lineOf(range.end);
    // Pulled past the other, a handle goes on as that one.
    if (_start.size > 0 &&
        (_start.at - to.bottomRight).distance +
                (_end.at - from.bottomLeft).distance <
            (_start.at - from.bottomLeft).distance +
                (_end.at - to.bottomRight).distance) {
      final start = _start;
      _start = _end;
      _end = start;
    }
    _start._go(from, onRight: isLeftward(range.start));
    _end._go(to, onRight: !isLeftward(range.end));
  }

  /// The character closest to [at] in the document, among those no farther from
  /// it than [reach] on pages read before. A step up or down counts [lean]
  /// times as much as one along the line.
  PdfTextSelectionPoint? _placeNear(
    Offset at, {
    required double reach,
    double lean = 1,
  }) {
    PdfTextSelectionPoint? best;
    var least = reach * reach;
    for (final (index, pageRect) in viewer.layout.pageLayouts.indexed) {
      final text = texts[index + 1];
      if (text == null || !pageRect.inflate(reach).contains(at)) {
        continue;
      }
      final page = viewer.pages[index];
      for (var i = 0; i < text.charRects.length; i++) {
        final own = text.charRects[i];
        if (own.right <= own.left ||
            own.top <= own.bottom ||
            text.fullText.codeUnitAt(i) <= 0x20) {
          continue;
        }
        final rect = own.toRectInDocument(page: page, pageRect: pageRect);
        final x = math.max(0, math.max(rect.left - at.dx, at.dx - rect.right));
        final y =
            math.max(0, math.max(rect.top - at.dy, at.dy - rect.bottom)) * lean;
        final far = (x * x + y * y).toDouble();
        if (far < least || (best == null && far <= least)) {
          least = far;
          best = PdfTextSelectionPoint(text, i);
        }
      }
    }
    return best;
  }

  PdfTextSelectionRange? _wordAt(PdfTextSelectionPoint? place) {
    if (place == null) {
      return null;
    }
    final text = place.text;
    final piece = text.getFragmentForTextIndex(place.index);
    final word = wordAround(
      text.fullText,
      place.index,
      piece?.index ?? 0,
      piece?.end ?? text.fullText.length,
    );
    return PdfTextSelectionRange.fromPoints(
      PdfTextSelectionPoint(text, word.start),
      PdfTextSelectionPoint(text, word.end - 1),
    );
  }

  /// The word closest to [at] in the document and no more than [reach] pixels
  /// from it.
  Future<PdfTextSelectionRange?> wordNear(
    Offset at, {
    required double reach,
  }) async {
    final span = reach / viewer.currentZoom;
    for (final (index, rect) in viewer.layout.pageLayouts.indexed) {
      if (rect.inflate(span).contains(at)) {
        await texts.of(index + 1);
      }
    }
    return viewer.isReady ? _wordAt(_placeNear(at, reach: span)) : null;
  }

  /// All from the word [held] to the one closest to [at].
  PdfTextSelectionRange? wordsBetween(PdfTextSelectionRange held, Offset at) {
    // A finger that runs along a line hardly keeps to it.
    final last = _wordAt(_placeNear(at, reach: 600, lean: 4));
    return last == null
        ? null
        : PdfTextSelectionRange.fromPoints(
            last.start < held.start ? last.start : held.start,
            last.end > held.end ? last.end : held.end,
          );
  }

  // The lens.

  static const lensSize = Size(168, 64);
  static final lensShape = AppShape.all(24);
  static const _follow = SpringSpec(900, 1);

  SelectionDrop? _held;
  var _isLensOn = false;
  final _lens = SpringScalar();
  Offset _lensAt = Offset.zero;
  double _lensLine = 12;
  final _lensX = SpringScalar();
  final _lensY = SpringScalar();
  final _lensHeight = SpringScalar();

  /// How much of the lens is there.
  double get lens => ((_isLensOn ? 1 : 0) + _lens.x).clamp(0.0, 1.0);

  /// The end that is held from now on, until [release].
  void grab({required bool end}) {
    _held = end ? _end : _start;
    if (!_isLensOn) {
      _isLensOn = true;
      _lens.x -= 1;
    }
    _aim();
    wake();
  }

  void release() {
    if (_isLensOn) {
      _isLensOn = false;
      _lens.x += 1;
      wake();
    }
    _held = null;
  }

  void _aim() {
    final held = _held;
    if (held == null) {
      return;
    }
    final line = held._line;
    final at = Offset(held._target.dx, line.center.dy);
    if (lens > 0) {
      _lensX.x += _lensAt.dx - at.dx;
      _lensY.x += _lensAt.dy - at.dy;
      _lensHeight.x += _lensLine - line.height;
    } else {
      _lensX.stop();
      _lensY.stop();
      _lensHeight.stop();
    }
    _lensAt = at;
    _lensLine = line.height;
  }

  Offset get _lensCenter => _lensAt + Offset(_lensX.x, _lensY.x);

  double get _lensLineNow => math.max(1, _lensLine + _lensHeight.x);

  /// What the lens shows, in the document: the line and some of those around.
  Rect get lensView => Rect.fromCenter(
    center: _lensCenter,
    width: _lensLineNow * 2.1 * lensSize.aspectRatio,
    height: _lensLineNow * 2.1,
  );

  /// Where the lens stands in the view: over the line it shows.
  Offset get lensPlace {
    final at = MatrixUtils.transformPoint(viewer.value, _lensCenter);
    final view = viewer.viewSize;
    return Offset(
      (at.dx - lensSize.width / 2).clamp(
        8,
        math.max(8, view.width - lensSize.width - 8),
      ),
      math.max(
        8,
        at.dy -
            _lensLineNow * viewer.currentZoom / 2 -
            lensSize.height -
            16 +
            (1 - lens) * 12,
      ),
    );
  }

  /// It grows and shrinks towards the text.
  double get lensScale => 0.7 + 0.3 * lens;

  Path get _lensOutline {
    final place = lensPlace & lensSize;
    final size = lensSize * lensScale;
    return lensShape.getOuterPath(
      Rect.fromLTWH(
        place.center.dx - size.width / 2,
        place.bottom - size.height,
        size.width,
        size.height,
      ),
    );
  }

  /// How far a finger may land from a handle and still have it.
  static const grip = 44.0;

  /// Whether a press there is one on a handle.
  bool isOnDrop(Offset position) =>
      _byTouch &&
      _own != null &&
      [_start, _end].any((drop) {
        final at = MatrixUtils.transformPoint(viewer.value, drop._target);
        return Rect.fromLTWH(
          drop._onRight ? at.dx - 12 : at.dx + 12 - grip,
          at.dy - 6,
          grip,
          grip,
        ).contains(position);
      });

  /// Where the viewer is to put what a finger pulls at, from where it would.
  Offset gripOffset(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerTextSelectionAnchorHandleState state,
  ) {
    final isStart = anchor.type == PdfTextSelectionAnchorType.a;
    final runsLeft =
        anchor.direction == PdfTextDirection.rtl ||
        anchor.direction == PdfTextDirection.vrtl;
    return Offset(
      isStart == runsLeft ? -12 : 12,
      isStart ? anchor.rect.height * viewer.currentZoom + grip - 6 : -6,
    );
  }

  /// True while anything still moves.
  bool step(double dt) {
    var moves = _own?.step(dt) ?? false;
    for (final picked in _leaving) {
      moves = picked.step(dt) || moves;
    }
    _leaving.removeWhere((picked) => picked.strength <= 0);
    for (final drop in drops) {
      moves = drop._step(dt) || moves;
    }
    _dropped.removeWhere((drop) => drop.size <= 0);
    moves = _lens.step(dt, Springs.fade, epsilon: 0.004) || moves;
    moves = _lensX.step(dt, _follow) || moves;
    moves = _lensY.step(dt, _follow) || moves;
    moves = _lensHeight.step(dt, _follow) || moves;
    notifyListeners();
    return moves;
  }

  void paint(
    Canvas canvas,
    Rect pageRect,
    PdfPage page, {
    required bool onDark,
  }) {
    _sync();
    Rect placeOf(PdfRect rect) =>
        rect.toRectInDocument(page: page, pageRect: pageRect);
    for (final picked in [..._leaving, ?_own]) {
      final strength = picked.strength;
      if (strength > 0) {
        picked.pages[page.pageNumber]?.paint(
          canvas,
          placeOf,
          Paint()
            ..color = onDark
                ? color.withValues(alpha: 0.42 * strength)
                : Color.lerp(const Color(0xFFFFFFFF), color, 0.28 * strength)!
            ..blendMode = onDark ? BlendMode.srcOver : BlendMode.multiply,
        );
      }
    }
  }
}

/// The handles, over the pages.
class SelectionDrops extends StatelessWidget {
  const SelectionDrops({super.key, required this.selection});

  final ReaderSelection selection;

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: CustomPaint(painter: _DropPainter(selection)));
}

class _DropPainter extends CustomPainter {
  _DropPainter(this.selection)
    : super(repaint: Listenable.merge([selection, selection.viewer]));

  final ReaderSelection selection;

  @override
  void paint(Canvas canvas, Size size) {
    if (!selection.viewer.isReady) {
      return;
    }
    final lens = selection.lens;
    if (lens <= 0) {
      _paintDrops(canvas);
      return;
    }
    // The lens stands over them, though it is part of the viewer below.
    final outline = selection._lensOutline;
    canvas
      ..save()
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect((Offset.zero & size).inflate(100))
          ..addPath(outline, Offset.zero),
      );
    _paintDrops(canvas);
    canvas.restore();
    if (lens < 1) {
      canvas
        ..save()
        ..clipPath(outline)
        ..saveLayer(
          outline.getBounds(),
          Paint()..color = Color.fromRGBO(0, 0, 0, 1 - lens),
        );
      _paintDrops(canvas);
      canvas
        ..restore()
        ..restore();
    }
  }

  void _paintDrops(Canvas canvas) {
    const radius = Radius.circular(SelectionDrop.radius);
    final shape = RRect.fromLTRBAndCorners(
      0,
      0,
      SelectionDrop.radius * 2,
      SelectionDrop.radius * 2,
      topLeft: const Radius.circular(1.5),
      topRight: radius,
      bottomLeft: radius,
      bottomRight: radius,
    );
    for (final drop in selection.drops) {
      final scale = drop.size;
      if (scale <= 0) {
        continue;
      }
      final tip = MatrixUtils.transformPoint(selection.viewer.value, drop.at);
      canvas
        ..save()
        ..translate(tip.dx, tip.dy)
        ..scale(scale * drop.side, scale)
        ..drawRRect(
          shape.shift(const Offset(0, 1.5)),
          Paint()
            ..color = const Color(0x33000000)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
        )
        ..drawRRect(shape, Paint()..color = selection.color)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_DropPainter oldDelegate) =>
      selection != oldDelegate.selection;
}
