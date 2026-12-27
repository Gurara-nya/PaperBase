import 'dart:math' as math;

import '../model/model.dart';

/// One run in the displayed answer. Widgets occupy one position in a Flutter
/// paragraph even if the TeX or citation they stand for is much longer.
class ExcerptRun {
  const ExcerptRun.text(this.text)
    : source = null,
      atomic = false,
      code = false;
  const ExcerptRun.code(this.text) : source = null, atomic = false, code = true;
  const ExcerptRun.math(this.text) : source = null, atomic = true, code = false;
  const ExcerptRun.reference(MemoSource this.source)
    : text = '',
      atomic = true,
      code = false;

  final String text;
  final MemoSource? source;
  final bool atomic, code;
  int get length => atomic ? 1 : text.length;
}

/// Resolve evidence within a single paragraph, list item or table cell.
/// Offsets come from the rendered paragraph, not a search for selected words.
class ExcerptLine {
  ExcerptLine(this.runs);
  final List<ExcerptRun> runs;
  int get length => runs.fold(0, (n, r) => n + r.length);
  List<int> get widgets {
    final result = <int>[];
    var at = 0;
    for (final r in runs) {
      if (r.atomic) result.add(at);
      at += r.length;
    }
    return result;
  }

  static final _breaks = RegExp(r'[。！？!?；;\n]|\.(?=\s|\uFFFC|$)');
  static final _badges = RegExp(r'\uFFFC(?:[ \t]*\uFFFC)*');
  static final _trailing = RegExp(r'[。！？!?；;.，,：:“”"’）) \t]+$');
  static final _newClause = RegExp(r'^\s*[。，、！？!?；;.,\n]');
  static final _unknown = RegExp(r'\[\d{1,6}(?:\s*[,，、\-–—~]\s*\d{1,6})*\]');

  List<ExcerptRun> pick(int start, int end) {
    if (start >= end) return const [];
    final refs = <int, ExcerptRun>{};
    final plain = StringBuffer();
    for (final run in runs) {
      if (run.source != null) {
        refs[plain.length] = run;
        plain.write('\uFFFC');
      } else if (run.code || run.atomic) {
        plain.write('x' * run.length);
      } else {
        plain.write(run.text.replaceAll('\uFFFC', ' '));
      }
    }
    final text = plain.toString();
    final picked = <ExcerptRun>[];
    final after = <ExcerptRun>[];
    // A claim may have its markers just outside the drag, including after
    // sentence punctuation. A previous badge ends that claim's scope.
    final groups = _badges.allMatches(text).toList();
    int previous = 0;
    for (final (i, g) in groups.indexed) {
      final before = text
          .substring(previous, g.start)
          .replaceFirst(_trailing, '');
      final cut = _breaks.allMatches(before).lastOrNull?.end ?? 0;
      final left = previous + cut;
      final right = previous + before.length;
      final next = groups.elementAtOrNull(i + 1)?.start ?? text.length;
      final tail = text.substring(g.end, next);
      final trailingEnd = _breaks.firstMatch(tail)?.start;
      final prefix =
          !_newClause.hasMatch(tail) &&
          (before.trim().isEmpty ||
              (right == g.start &&
                  (trailingEnd != null || next == text.length)));
      final leading =
          prefix &&
          start < g.end + (trailingEnd ?? tail.length) &&
          end > g.end &&
          tail
              .substring(
                math.max(0, start - g.end).clamp(0, tail.length),
                (end - g.end).clamp(0, tail.length),
              )
              .trim()
              .isNotEmpty;
      final match =
          start < right &&
          end > left &&
          text
              .substring(math.max(start, left), math.min(end, right))
              .trim()
              .isNotEmpty;
      if (match || leading || start < g.end && end > g.start) {
        for (int k = g.start; k < g.end; k++) {
          final ref = refs[k];
          if (ref != null && (k < start || k >= end)) after.add(ref);
        }
      }
      previous = g.end;
    }
    var at = 0;
    for (final r in runs) {
      final next = at + r.length;
      if (at < end && next > start) {
        if (r.atomic) {
          picked.add(r);
        } else {
          final span = r.text.substring(
            math.max(start - at, 0),
            math.min(end - at, r.length),
          );
          picked.add(
            ExcerptRun.text(
              r.code
                  ? '`$span`'
                  : span.replaceAllMapped(_unknown, (m) => '`${m[0]}`'),
            ),
          );
        }
      }
      at = next;
    }
    if (after.isNotEmpty && picked.isNotEmpty) {
      final last = picked.last;
      if (last.source == null && !last.atomic) {
        picked[picked.length - 1] = ExcerptRun.text(last.text.trimRight());
      }
      for (final ref in after) {
        if (!picked.any((p) => p.source?.sameLocation(ref.source!) ?? false)) {
          picked.add(ref);
        }
      }
    }
    return picked;
  }
}

/// A snapshot taken before dismissing the selection menu. It holds source
/// objects rather than answer-local numbers, so it can be appended safely.
class AnswerExcerpt {
  AnswerExcerpt(Iterable<ExcerptRun> runs) : runs = List.unmodifiable(runs);
  final List<ExcerptRun> runs;
  late final List<MemoSource> sources = _sources();
  List<MemoSource> _sources() {
    final unique = <MemoSource>[];
    for (final r in runs) {
      final s = r.source;
      if (s != null && !unique.any((v) => v.sameLocation(s))) unique.add(s);
    }
    return List.unmodifiable(unique);
  }

  bool get isEmpty =>
      runs.every((r) => r.source == null && r.text.trim().isEmpty);

  Memo appendTo(Memo note) {
    // Keep a user's existing highlight when the model cited the exact same
    // passage. Matching only the quote could confuse repeated occurrences.
    MemoSource resolve(MemoSource s) {
      if (s.at == null || s.quote.isEmpty) return s;
      return note.sources
              .where(
                (old) =>
                    old.highlightId.isNotEmpty &&
                    old.paperId == s.paperId &&
                    old.page == s.page &&
                    old.at == s.at &&
                    old.quote == s.quote,
              )
              .firstOrNull ??
          s;
    }

    final targets = sources.map(resolve).toList();
    final (linked, added) = note.attach(targets);
    final markers = [
      for (final s in targets)
        added.firstWhere((v) => v.sameLocation(s)).marker,
    ];
    final body = StringBuffer();
    for (final run in runs) {
      final source = run.source;
      if (source == null) {
        body.write(run.text);
      } else {
        body.write(markers[sources.indexWhere((s) => s.sameLocation(source))]);
      }
    }
    final excerpt = body.toString().trim();
    if (excerpt.isEmpty) return note;
    final gap = note.body.isEmpty || note.body.endsWith('\n\n')
        ? ''
        : note.body.endsWith('\n')
        ? '\n'
        : '\n\n';
    return linked.copyWith(body: '${note.body}$gap$excerpt');
  }
}
