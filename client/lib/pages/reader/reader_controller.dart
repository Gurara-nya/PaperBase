import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/theme.dart';
import '../../data/quotes.dart';
import '../../model/model.dart';
import '../../ui/motion/motion.dart';
import 'located_text.dart';
import 'reader_finds.dart';
import 'reader_glide.dart';
import 'reader_selection.dart';

/// A mark over text that is drawn along its lines and fades when it goes.
class _Mark {
  _Mark(this.at, this.color) : target = color;

  final LocatedText at;
  Color color;
  Color target;

  /// Both hold how far they still are from where they go.
  final reveal = SpringScalar(-1);
  final strength = SpringScalar();
  var leaving = false;

  double get shown => (1 + reveal.x).clamp(0.0, 1.0);

  double get opacity => ((leaving ? 0 : 1) + strength.x).clamp(0.0, 1.0);

  void leave() {
    if (!leaving) {
      leaving = true;
      strength.x += 1;
    }
  }

  bool step(double dt) {
    final a = reveal.step(dt, const SpringSpec(42, 1), epsilon: 0.002);
    final b = strength.step(dt, const SpringSpec(150, 1), epsilon: 0.004);
    var c = false;
    if (color != target) {
      color = Color.lerp(color, target, 1 - math.exp(-dt * 14))!;
      c = true;
      if ((color.r - target.r).abs() +
              (color.g - target.g).abs() +
              (color.b - target.b).abs() <
          0.01) {
        color = target;
      }
    }
    return a || b || c;
  }
}

/// Drives an open paper: where it stands, the marks on it, the passage being
/// pointed at and the search in it.
class ReaderController extends ChangeNotifier {
  ReaderController(TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
    viewer.addListener(_watchOrigin);
  }

  final viewer = PdfViewerController();

  /// Goes to a find at an even pace however far it is.
  late final searcher = PdfTextSearcher(
    viewer,
    onNavigateToMatch: (_, match) {
      _handleSearch();
      return _bringIntoView(
        viewer.calcRectForRectInsidePage(
          pageNumber: match.pageNumber,
          rect: match.bounds,
        ),
      );
    },
  )..addListener(_handleSearch);

  late final _finds = ReaderFinds(
    searcher: searcher,
    isSeen: _isSeen,
    wake: _wake,
  );

  late final selection = ReaderSelection(
    viewer: viewer,
    texts: _texts,
    wake: _wake,
  );

  /// The page that was being read when the search began.
  int? _searchFrom;

  late final _glide = ReaderGlide(viewer: viewer, wake: _wake);

  /// The page a turn still on its way leads to.
  int? _bound;

  ReaderSight? _origin;
  Timer? _originFor;

  /// Whether the place read before a jump is still known, for a while after it.
  bool get canGoBack => _origin != null;

  late final Ticker _ticker;
  final _clock = StepClock();
  final _marks = <String, _Mark>{};
  final _leaving = <_Mark>[];
  final _locating = <String, Object>{};
  Map<String, Highlight> _wantedMarks = {};
  _Mark? _pointed;
  Timer? _pointedFor;
  final _texts = PageTexts();
  PdfDocument? _document;
  ({Passage? passage, int? page, void Function()? onMissing})? _pending;
  int _jumpId = 0;
  var _disposed = false;

  /// Null until the document is open.
  PdfDocument? get document => _document;

  /// Marks over a dark page add light instead of taking it.
  bool onDark = false;

  void _handleSearch() {
    if (!_disposed) {
      _finds.sync();
      notifyListeners();
    }
  }

  bool _isSeen(int page) =>
      viewer.isReady &&
      page <= viewer.layout.pageLayouts.length &&
      viewer.layout.pageLayouts[page - 1].overlaps(viewer.visibleRect);

  void open(PdfDocument document) {
    if (_document != document) {
      _locating.clear();
      _wantedMarks = {};
      _marks.clear();
      _leaving.clear();
    }
    _document = document;
    _texts.open(document);
    notifyListeners();
    if (_pending case final target?) {
      _pending = null;
      unawaited(
        jump(
          passage: target.passage,
          page: target.page,
          onMissing: target.onMissing,
        ),
      );
    }
  }

  /// Looks for [query] in the paper, from the page read when the search began.
  void search(String query) {
    final wanted = query.trim();
    if (wanted.isEmpty) {
      _searchFrom = null;
      searcher.resetTextSearch();
      return;
    }
    _searchFrom ??= viewer.isReady ? viewer.pageNumber : null;
    searcher.startTextSearch(wanted, startPageNumber: _searchFrom);
  }

  /// Where [quote] stands, looked for on [page] first, closest to its
  /// character [near], and then on the pages around it.
  Future<LocatedText?> locate(String quote, int page, {int? near}) async {
    final document = _document;
    if (document == null || quote.isEmpty) {
      return null;
    }
    final count = document.pages.length;
    final order = [for (var i = 0; i < count; i++) i + 1]
      ..sort((a, b) => (a - page).abs().compareTo((b - page).abs()));
    for (final number in order) {
      final text = await _texts.of(number);
      if (_disposed || document != _document) return null;
      if (text == null) {
        continue;
      }
      final range = locateQuote(
        text.fullText,
        quote,
        near: number == page ? near : null,
      );
      if (range != null) {
        final found = LocatedText.of(text, range.start, range.end);
        if (found.lines.isNotEmpty) {
          return found;
        }
      }
    }
    return null;
  }

  /// Makes the marks on the pages those of [highlights].
  Future<void> syncMarks(List<Highlight> highlights) async {
    final next = {
      for (final h in highlights)
        if (h.quote.trim().isNotEmpty) h.id: h,
    };
    for (final old in _wantedMarks.values) {
      final current = next[old.id];
      if (current == null ||
          old.page != current.page ||
          old.at != current.at ||
          old.quote != current.quote) {
        _locating.remove(old.id);
        final removed = _marks.remove(old.id);
        if (removed != null) _leaving.add(removed..leave());
      }
    }
    _wantedMarks = next;
    for (final entry in next.values) {
      final color = highlightColors[entry.color % highlightColors.length];
      if (_marks[entry.id] case final mark?) {
        mark.target = color;
      } else if (!_locating.containsKey(entry.id)) {
        final token = _locating[entry.id] = Object();
        unawaited(
          locate(entry.quote, entry.page, near: entry.at).then((found) {
            if (_locating[entry.id] != token || _disposed) return;
            _locating.remove(entry.id);
            final wanted = _wantedMarks[entry.id];
            if (found != null && wanted != null) {
              _marks[entry.id] = _Mark(
                found,
                highlightColors[wanted.color % highlightColors.length],
              );
              _wake();
            }
          }),
        );
      }
    }
    _wake();
  }

  /// The highlight under a place in the document.
  String? markAt(Offset place) {
    for (final entry in _marks.entries) {
      if (_linesOf(entry.value.at)
          .any((line) => line.inflate(3).contains(place))) {
        return entry.key;
      }
    }
    return null;
  }

  /// The box around a highlight, in the document.
  Rect? boundsOfMark(String id) => switch (_marks[id]) {
    final mark? => boundsOf(mark.at),
    null => null,
  };

  Rect boundsOf(LocatedText at) =>
      viewer.calcRectForRectInsidePage(pageNumber: at.page, rect: at.bounds);

  Iterable<Rect> _linesOf(LocatedText at) => at.lines.map(
    (line) => viewer.calcRectForRectInsidePage(pageNumber: at.page, rect: line),
  );

  /// Goes to a passage and points at it, or to a page.
  Future<void> jump({
    Passage? passage,
    int? page,
    void Function()? onMissing,
  }) async {
    final jumpId = ++_jumpId;
    if (_document == null || !viewer.isReady) {
      _pending = (passage: passage, page: page, onMissing: onMissing);
      return;
    }
    if (passage != null && passage.quote.trim().isNotEmpty) {
      final found = await locate(passage.quote, passage.page, near: passage.at);
      if (_disposed || _jumpId != jumpId) {
        return;
      }
      if (found != null) {
        point(found);
        await _bringIntoView(boundsOf(found));
        return;
      }
      onMissing?.call();
    }
    final number = (page ?? passage?.page ?? 1).clamp(1, viewer.pageCount);
    _depart();
    await _goToPage(number);
  }

  /// Shows the paper from [spot] of a page on, a share of its height, with no
  /// way there. For the start, while nothing can be seen yet.
  void begin(int page, double spot) {
    final zoom = viewer.currentZoom;
    final rect = viewer.layout.pageLayouts[page.clamp(1, viewer.pageCount) - 1];
    final top = spot == 0
        ? rect.top - 14 / zoom
        : rect.top + rect.height * spot;
    viewer.value = viewer.calcMatrixFor(
      Offset(viewer.centerPosition.dx, top + viewer.viewSize.height / 2 / zoom),
      zoom: zoom,
      viewSize: viewer.viewSize,
    );
  }

  /// Turns [by] pages, counted from where a turn still running leads.
  Future<void> turn(int by) async {
    final number = ((_bound ?? viewer.pageNumber ?? 1) + by).clamp(
      1,
      viewer.pageCount,
    );
    _bound = number;
    await _goToPage(number);
    if (_bound == number) {
      _bound = null;
    }
  }

  // The viewer's own way would show the last page from its foot.
  Future<void> _goToPage(int number) =>
      _bringTop(viewer.layout.pageLayouts[number - 1].top);

  /// Remembers the place being read, the first one of several jumps in a row.
  void _depart() {
    _origin ??= _glide.goal;
    _originFor?.cancel();
    _originFor = Timer(const Duration(seconds: 20), _forgetOrigin);
    notifyListeners();
  }

  // Whoever finds the way back alone needs no help with it.
  void _watchOrigin() {
    if (_origin case final origin?
        when !_disposed && viewer.isReady && !_glide.isUnderway) {
      final way = (viewer.centerPosition - origin.center).dy.abs();
      if (way < viewer.visibleRect.height * 0.4) {
        _forgetOrigin();
      }
    }
  }

  void _forgetOrigin() {
    _originFor?.cancel();
    if (_origin != null && !_disposed) {
      _origin = null;
      notifyListeners();
    }
  }

  /// Back to the place read before the jump.
  Future<void> goBack() {
    final origin = _origin;
    _forgetOrigin();
    return origin == null
        ? Future.value()
        : _glide.to(origin.center, zoom: origin.zoom);
  }

  /// Moves the view by [way], in pixels.
  void scroll(Offset way) {
    final goal = _glide.goal;
    unawaited(
      _glide.to(goal.center + way / goal.zoom, spring: ReaderGlide.keys),
    );
  }

  void goToEnd() => unawaited(
    _glide.to(Offset(_glide.goal.center.dx, viewer.documentSize.height)),
  );

  /// Whether a page is wider than the view.
  bool get isWide =>
      viewer.documentSize.width * viewer.currentZoom >
      viewer.viewSize.width + 1;

  /// Closer to [at], or back to the width a page is read at.
  void toggleZoom(Offset at) {
    final (:center, :zoom) = _glide.goal;
    final fit = viewer.coverScale;
    if (zoom > fit * 1.05) {
      unawaited(fitWidth());
      return;
    }
    final close = math.min(fit * 2, viewer.maxScale);
    unawaited(
      _glide.to(
        at + (center - at) * (zoom / close),
        zoom: close,
        spring: ReaderGlide.sizing,
      ),
    );
  }

  /// Zooms about the middle of the view.
  void zoomBy(double factor) {
    final goal = _glide.goal;
    unawaited(
      _glide.to(
        goal.center,
        zoom: (goal.zoom * factor).clamp(viewer.minScale, viewer.maxScale),
        spring: ReaderGlide.sizing,
      ),
    );
  }

  Future<void> _bringIntoView(Rect rect) {
    final (:center, :zoom) = _glide.goal;
    final size = viewer.viewSize / zoom;
    final view = Rect.fromCenter(
      center: center,
      width: size.width,
      height: size.height,
    );
    // Already well in view: the page stays where it is.
    if (rect.top > view.top + view.height * 0.08 &&
        rect.bottom < view.bottom - view.height * 0.16 &&
        rect.left >= view.left &&
        rect.right <= view.right) {
      return Future.value();
    }
    final x = rect.width > view.width || rect.left < view.left
        ? rect.left + view.width / 2 - 12 / zoom
        : rect.right > view.right
        ? rect.right - view.width / 2 + 12 / zoom
        : center.dx;
    _depart();
    return _glide.to(Offset(x, rect.top + view.height * 0.24));
  }

  /// The place of [dest] in the document.
  double topOf(PdfDest dest) {
    final rect = viewer.layout.pageLayouts[dest.pageNumber - 1];
    final page = viewer.pages[dest.pageNumber - 1];
    final y = dest.command == PdfDestCommand.xyz
        ? dest.params?.elementAtOrNull(1)
        : null;
    return y == null || y <= 0
        ? rect.top
        : rect.top + (page.height - y) / page.height * rect.height;
  }

  Future<void> goToDest(PdfDest dest) {
    _depart();
    return _bringTop(topOf(dest));
  }

  /// Scrolls until [y] is just under the top edge.
  Future<void> _bringTop(double y) {
    final (:center, :zoom) = _glide.goal;
    return _glide.to(
      Offset(center.dx, y + (viewer.viewSize.height / 2 - 14) / zoom),
    );
  }

  /// Back to the width a page is read at, with the same line at the top.
  Future<void> fitWidth() {
    final (:center, :zoom) = _glide.goal;
    final half = viewer.viewSize.height / 2;
    final fit = viewer.coverScale;
    return _glide.to(
      Offset(
        viewer.documentSize.width / 2,
        center.dy - half / zoom + half / fit,
      ),
      zoom: fit,
      spring: ReaderGlide.sizing,
    );
  }

  void point(LocatedText at) {
    unpoint();
    _pointed = _Mark(at, const Color(0xFF9CC9FF));
    _pointedFor = Timer(const Duration(seconds: 6), unpoint);
    _wake();
  }

  void unpoint() {
    _pointedFor?.cancel();
    if (_pointed case final mark?) {
      _leaving.add(mark..leave());
      _pointed = null;
      _wake();
    }
  }

  void _wake() {
    if (!_disposed && !_ticker.isActive) {
      _clock.reset();
      unawaited(_ticker.start());
    }
  }

  void _tick(Duration elapsed) {
    final dt = _clock.advance(elapsed);
    var moving = false;
    for (final mark in [..._marks.values, ..._leaving, ?_pointed]) {
      moving = mark.step(dt) || moving;
    }
    _leaving.removeWhere((mark) => mark.opacity <= 0);
    moving = _finds.step(dt) || moving;
    moving = selection.step(dt) || moving;
    moving = _glide.step(dt) || moving;
    if (!moving && _leaving.isEmpty) {
      _ticker.stop();
    }
    if (viewer.isReady) {
      viewer.invalidate();
    }
  }

  void paintFinds(Canvas canvas, Rect pageRect, PdfPage page) =>
      _finds.paint(canvas, pageRect, page);

  void paintSelection(Canvas canvas, Rect pageRect, PdfPage page) =>
      selection.paint(canvas, pageRect, page, onDark: onDark);

  void paintMarks(Canvas canvas, Rect pageRect, PdfPage page) {
    for (final mark in _marks.values.followedBy(_leaving)) {
      _paint(canvas, pageRect, page, mark);
    }
    if (_pointed case final mark?) {
      _paint(canvas, pageRect, page, mark);
    }
  }

  void _paint(Canvas canvas, Rect pageRect, PdfPage page, _Mark mark) {
    if (mark.at.page != page.pageNumber || mark.opacity <= 0) {
      return;
    }
    final paint = Paint()
      ..color = onDark
          ? mark.color.withValues(alpha: 0.34 * mark.opacity)
          : Color.lerp(
              const Color(0xFFFFFFFF),
              mark.color,
              0.62 * mark.opacity,
            )!
      ..blendMode = onDark ? BlendMode.srcOver : BlendMode.multiply;
    final lines = [
      for (final line in mark.at.lines)
        line.toRectInDocument(page: page, pageRect: pageRect),
    ];
    // The pen runs along the lines one after the other.
    var left =
        mark.shown * lines.fold<double>(0, (sum, line) => sum + line.width);
    for (final line in lines) {
      if (left <= 0) {
        break;
      }
      final width = math.min(left, line.width);
      left -= line.width;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            line.left - 1,
            line.top - line.height * 0.08,
            width + 2,
            line.height * 1.16,
          ),
          Radius.circular(line.height * 0.18),
        ),
        paint,
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    viewer.removeListener(_watchOrigin);
    _pointedFor?.cancel();
    _originFor?.cancel();
    _ticker.dispose();
    selection.dispose();
    searcher
      ..removeListener(_handleSearch)
      ..dispose();
    super.dispose();
  }
}
