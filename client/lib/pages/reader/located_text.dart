import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart';

/// The text of a paper's pages, as far as it has been read.
class PageTexts {
  late PdfDocument _document;
  final _asked = <int, Future<PdfPageText?>>{};
  final _read = <int, PdfPageText>{};

  void open(PdfDocument document) {
    _document = document;
    _asked.clear();
    _read.clear();
  }

  /// Null until [of] has read it.
  PdfPageText? operator [](int page) => _read[page];

  Future<PdfPageText?> of(int page) => _asked.putIfAbsent(page, () async {
    final document = _document;
    try {
      final own = await document.pages[page - 1].ensureLoaded();
      final text = await own.loadStructuredText();
      if (document == _document) {
        _read[page] = text;
      }
      return text;
    } on Object {
      return null;
    }
  });
}

/// A line of a page's text, or the part of one from the character at [start] to
/// the one before [end].
class TextLine {
  TextLine._(this.text, this.start, this._rect) : _end = start + 1;

  /// The lines [text] has between [start] and [end].
  static List<TextLine> of(PdfPageText text, int start, int end) {
    final lines = <TextLine>[];
    for (var i = start; i < end; i++) {
      final rect = text.charRects[i];
      if (rect.right <= rect.left ||
          rect.top <= rect.bottom ||
          text.fullText.codeUnitAt(i) <= 0x20) {
        continue;
      }
      if (lines.isNotEmpty) {
        final line = lines.last;
        final own = line.rect;
        final middle = (rect.top + rect.bottom) / 2;
        final height = own.top - own.bottom;
        if (middle < own.top &&
            middle > own.bottom &&
            rect.left > own.left - height &&
            rect.left < own.right + height * 3) {
          line
            .._end = i + 1
            .._rect = PdfRect(
              math.min(own.left, rect.left),
              math.max(own.top, rect.top),
              math.max(own.right, rect.right),
              math.min(own.bottom, rect.bottom),
            );
          continue;
        }
      }
      lines.add(TextLine._(text, i, rect));
    }
    return lines;
  }

  final PdfPageText text;
  final int start;
  int _end;
  PdfRect _rect;

  int get end => _end;

  PdfRect get rect => _rect;

  bool get _runsLeft =>
      end - start > 1 &&
      text.charRects[end - 1].left < text.charRects[start].left;

  /// How far along the line [place] is, which may lie within a character.
  double _along(double place) {
    final index = place.floor().clamp(start, end - 1);
    final own = text.charRects[index];
    final part = (place - index).clamp(0.0, 1.0);
    return _runsLeft
        ? own.right + (own.left - own.right) * part
        : own.left + (own.right - own.left) * part;
  }

  /// What of the line lies between two places in the text.
  PdfRect? between(double from, double to) {
    if (to <= from || to <= start || from >= end) {
      return null;
    }
    final a = from <= start ? null : _along(from);
    final b = to >= end ? null : _along(to);
    final (left, right) = _runsLeft ? (b, a) : (a, b);
    final part = PdfRect(
      left ?? rect.left,
      rect.top,
      right ?? rect.right,
      rect.bottom,
    );
    return part.right > part.left ? part : null;
  }
}

/// A stretch of text on a page, line by line.
class LocatedText {
  const LocatedText(this.page, this.lines);

  factory LocatedText.of(PdfPageText text, int start, int end) => LocatedText(
    text.pageNumber,
    [for (final line in TextLine.of(text, start, end)) line.rect],
  );

  final int page;
  final List<PdfRect> lines;

  PdfRect get bounds => lines.reduce(
    (a, b) => PdfRect(
      math.min(a.left, b.left),
      math.max(a.top, b.top),
      math.max(a.right, b.right),
      math.min(a.bottom, b.bottom),
    ),
  );
}
