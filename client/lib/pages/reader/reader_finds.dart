import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../ui/motion/motion.dart';
import 'located_text.dart';

/// A stretch of a page's text the search came upon. It keeps its place while
/// the query grows or shrinks and only its ends move.
class _Find {
  _Find(this.start, this.end, this.lines);

  static const _fade = SpringSpec(260, 1);
  static const _reach = SpringSpec(420, 0.9);
  static const _bounce = SpringSpec(420, 0.42);

  int start;
  int end;
  List<PdfRect> lines;
  var lit = false;
  var leaving = false;

  /// Each holds how far it still is from where it goes.
  final _strength = SpringScalar();
  final _left = SpringScalar();
  final _right = SpringScalar();
  final _light = SpringScalar();
  final _swell = SpringScalar();

  double get strength => ((leaving ? 0 : 1) + _strength.x).clamp(0.0, 1.0);

  void appear() => _strength.x = -1;

  void leave() {
    if (!leaving) {
      leaving = true;
      _strength.x += 1;
    }
  }

  /// Whether this one can turn into the find over [start] to [end].
  bool passesInto(int start, int end, List<PdfRect> next) =>
      start < this.end &&
      end > this.start &&
      next.length == lines.length &&
      _level(next.first, lines.first) &&
      _level(next.last, lines.last);

  static bool _level(PdfRect a, PdfRect b) {
    final middle = (a.top + a.bottom) / 2;
    return middle < b.top && middle > b.bottom;
  }

  void passInto(int start, int end, List<PdfRect> next) {
    _left.x += lines.first.left - next.first.left;
    _right.x += lines.last.right - next.last.right;
    this.start = start;
    this.end = end;
    lines = next;
  }

  /// Marks the find being looked at, with a bounce where that can be [seen].
  void light(bool on, {required bool seen}) {
    if (on == lit) {
      return;
    }
    lit = on;
    if (seen) {
      _light.x += on ? -1 : 1;
      if (on) {
        _swell.v += 34;
      }
    }
  }

  bool step(double dt) {
    final a = _strength.step(dt, _fade, epsilon: 0.004);
    final b = _left.step(dt, _reach);
    final c = _right.step(dt, _reach);
    final d = _light.step(dt, _fade, epsilon: 0.004);
    final e = _swell.step(dt, _bounce, epsilon: 0.01);
    return a || b || c || d || e;
  }

  void paint(Canvas canvas, Rect Function(PdfRect) placeOf) {
    final strength = this.strength;
    if (strength <= 0) {
      return;
    }
    final color = Color.lerp(
      const Color(0x55FFC107),
      const Color(0x99FF9800),
      ((lit ? 1 : 0) + _light.x).clamp(0.0, 1.0),
    )!;
    final paint = Paint()..color = color.withValues(alpha: color.a * strength);
    for (final (index, line) in lines.indexed) {
      final left = line.left + (index == 0 ? _left.x : 0);
      final right = line.right + (index == lines.length - 1 ? _right.x : 0);
      if (right <= left) {
        continue;
      }
      final at = placeOf(PdfRect(left, line.top, right, line.bottom));
      final height = at.shortestSide;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          at.inflate(height * (0.06 + 0.2 * _swell.x)),
          Radius.circular(height * 0.18),
        ),
        paint,
      );
    }
  }
}

class _PageFinds {
  _PageFinds(this.session, this.own);

  int session;
  List<_Find> own;
  final leaving = <_Find>[];
}

/// Paints what a search found on the pages, where the package's own painter
/// lets finds spring up and go within a frame.
class ReaderFinds {
  ReaderFinds({
    required this.searcher,
    required this.isSeen,
    required this.wake,
  });

  final PdfTextSearcher searcher;

  /// Whether a page is on the screen, where changes have to be seen happening.
  final bool Function(int page) isSeen;

  /// Asks for [step] on the coming frames.
  final VoidCallback wake;

  /// More of them than this on a page only fade.
  static const _most = 400;

  final _pages = <int, _PageFinds>{};
  final _restless = <_Find>{};

  /// Takes over what the search came to: called whenever that changed.
  void sync() {
    if (searcher.pattern == null) {
      for (final MapEntry(key: page, value: finds) in _pages.entries.toList()) {
        if (isSeen(page)) {
          _dismiss(finds);
        } else {
          _pages.remove(page);
        }
      }
    } else {
      _pages.removeWhere(
        (page, finds) =>
            finds.session != searcher.searchSession && !isSeen(page),
      );
      for (final page in _pages.keys.toList()) {
        _take(page);
      }
    }
    _light();
    wake();
  }

  void _dismiss(_PageFinds finds) {
    for (final find in finds.own) {
      finds.leaving.add(find..leave());
      _restless.add(find);
    }
    finds.own = [];
  }

  ({int page, int start})? get _current {
    final index = searcher.currentIndex;
    if (index == null || index >= searcher.matches.length) {
      return null;
    }
    final match = searcher.matches[index];
    return (page: match.pageNumber, start: match.start);
  }

  void _light() {
    final current = _current;
    for (final MapEntry(key: page, value: finds) in _pages.entries) {
      final seen = isSeen(page);
      for (final find in finds.own) {
        final lit = current?.page == page && current?.start == find.start;
        if (lit != find.lit) {
          find.light(lit, seen: seen);
          _restless.add(find);
        }
      }
    }
  }

  /// Brings the finds of [page] up to those of the running search. Until that
  /// has been over the page, those of the last one stay.
  void _take(int page) {
    final session = searcher.searchSession;
    final last = _pages[page];
    final range = searcher.getMatchesRangeForPage(page);
    if (last?.session == session || range == null) {
      return;
    }
    final seen = isSeen(page);
    final finds = _pages[page] = (last ?? _PageFinds(session, []))
      ..session = session;
    final before = finds.own;
    final own = finds.own = <_Find>[];
    final glides =
        seen && before.length < _most && range.end - range.start < _most;
    var next = 0;
    void drop(_Find find) {
      if (seen) {
        finds.leaving.add(find..leave());
        _restless.add(find);
      }
    }

    for (var index = range.start; index < range.end; index++) {
      final match = searcher.matches[index];
      final lines = LocatedText.of(
        match.pageText,
        match.start,
        match.end,
      ).lines;
      if (lines.isEmpty) {
        continue;
      }
      while (next < before.length &&
          (!glides || before[next].end <= match.start)) {
        drop(before[next++]);
      }
      if (next < before.length &&
          before[next].passesInto(match.start, match.end, lines)) {
        final find = before[next++]..passInto(match.start, match.end, lines);
        own.add(find);
        _restless.add(find);
        continue;
      }
      final find = _Find(match.start, match.end, lines);
      if (seen) {
        find.appear();
        _restless.add(find);
      }
      own.add(find);
    }
    while (next < before.length) {
      drop(before[next++]);
    }
  }

  /// True while anything still moves.
  bool step(double dt) {
    _restless.removeWhere((find) => !find.step(dt));
    for (final finds in _pages.values) {
      finds.leaving.removeWhere((find) => find.strength <= 0);
    }
    return _restless.isNotEmpty;
  }

  void paint(Canvas canvas, Rect pageRect, PdfPage page) {
    final number = page.pageNumber;
    if (searcher.pattern != null &&
        _pages[number]?.session != searcher.searchSession) {
      _take(number);
      _light();
      if (_restless.isNotEmpty) {
        wake();
      }
    }
    final finds = _pages[number];
    if (finds == null) {
      return;
    }
    Rect placeOf(PdfRect rect) =>
        rect.toRectInDocument(page: page, pageRect: pageRect);
    for (final find in finds.leaving) {
      find.paint(canvas, placeOf);
    }
    for (final find in finds.own) {
      if (!find.lit) {
        find.paint(canvas, placeOf);
      }
    }
    // On top, as it may swell over its neighbors.
    for (final find in finds.own) {
      if (find.lit) {
        find.paint(canvas, placeOf);
      }
    }
  }
}
