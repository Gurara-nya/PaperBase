import 'dart:io';
import 'dart:math' as math;

import '../model/model.dart';
import 'knowledge_search.dart';
import 'local_backend.dart';
import 'nas_http.dart';
import 'pdf_extractor.dart';

/// Only the selected paper is read. A missing lexical match never prevents
/// the model from seeing the document, including on a streaming-only reader.
class PaperReading {
  PaperReading(
    this.paper,
    List<String> pages, {
    this.knowledge = const KnowledgeBase(),
    this.glossary = const [],
  }) : pageCount = math.max(paper.pages, pages.length),
       segments = [
         for (final (i, text) in pages.indexed)
           ..._paragraphs(paper.id, i + 1, text),
       ];

  final Paper paper;
  final KnowledgeBase knowledge;
  final List<GlossaryEntry> glossary;
  final int pageCount;
  final List<Passage> segments;

  static Future<PaperReading?> load(
    Paper paper,
    LocalBackend backend,
    NasHttpClient? nas,
  ) async {
    if (paper.demo) return null;
    List<String>? local;
    try {
      local = await backend.loadPages(paper);
    } on FileSystemException {
      // A remote copy can still be available.
    } on FormatException {
      // Ignore an unreadable text cache.
    }
    int readable(List<String>? pages) =>
        pages?.where((page) => page.trim().isNotEmpty).length ?? 0;
    final count = readable(local);
    if (nas != null && (count == 0 || local!.length < paper.pages)) {
      try {
        final raw = await nas.fetchPaperFullText(paper.id);
        if (raw != null) {
          final remote = parsePagesText(raw);
          if (readable(remote) > count) {
            // Never cache an in-flight response after a PDF replacement.
            final current = backend.readLibrary().papers[paper.id];
            if (current == null ||
                current.digest != paper.digest ||
                current.file != paper.file) {
              return null;
            }
            local = remote;
            final cache = textCacheFile(backend.store, paper.id);
            try {
              await cache.parent.create(recursive: true);
              final tmp = File(
                '${cache.path}.qa-${DateTime.now().microsecondsSinceEpoch}.tmp',
              );
              await tmp.writeAsString(raw, flush: true);
              await tmp.rename(cache.path);
              backend.markTextPrepared(paper.id);
            } on FileSystemException {
              // A read-only cache must not block answering from memory.
            }
          }
        }
      } on Object {
        // An offline NAS must not discard local text or knowledge.
      }
    }
    if (readable(local) == 0) return null;
    return PaperReading(
      paper,
      local!,
      knowledge: backend.knowledge,
      glossary: backend.readSettings().translateGlossary,
    );
  }

  // Stay within a single physical page. Offsets and quotes are verbatim, so
  // the reader can locate them even when the same sentence occurs twice.
  static Iterable<Passage> _paragraphs(String id, int page, String text) sync* {
    var start = 0;
    final boundary = RegExp(r'(?<=[.!?])\s+|[。！？]|\n\s*\n');
    while (start < text.length) {
      var end = text.length;
      if (end - start > 1000) {
        final window = text.substring(start + 560, start + 1000);
        end =
            start +
            560 +
            (boundary.allMatches(window).lastOrNull?.end ?? window.length);
        if ((text.codeUnitAt(end - 1) & 0xfc00) == 0xd800) end--;
      }
      final raw = text.substring(start, end);
      final quote = raw.trim();
      if (quote.isNotEmpty) {
        yield Passage(
          paperId: id,
          page: page,
          quote: quote,
          at: start + raw.indexOf(quote),
        );
      }
      start = end;
    }
  }

  /// A character budget plus a per-segment allowance bounds both the input
  /// and the number of citations for pathological PDFs with tiny pages.
  static const normalBudget = 92000;
  static const compactBudget = 16000;

  ({List<Passage> passages, String label}) select(
    String question, {
    int budget = normalBudget,
    Iterable<int> relatedPages = const [],
  }) {
    int cost(Passage p) => p.quote.length + 64;
    final allFit = segments.fold<int>(0, (n, p) => n + cost(p)) <= budget;
    final passages = allFit
        ? segments
        : _ranked(question, budget, relatedPages.toSet());
    final count = passages.map((p) => p.page).toSet().length;
    return (
      passages: passages,
      label: allFit && count == pageCount
          ? '全文 $count 页'
          : '正文选段 · $count/$pageCount 页',
    );
  }

  List<Passage> _ranked(String question, int budget, Set<int> related) {
    final pages = {
      for (final match in RegExp(
        r'(?:第\s*(\d{1,5})\s*页|(?:page|p\.)\s*(\d{1,5})\b)',
        caseSensitive: false,
      ).allMatches(question))
        int.parse(match[1] ?? match[2]!),
    };
    final terms = termsOf(question);
    // Expand locally using the user's terms and the library's bilingual
    // concept names. No translation request or other paper text is sent.
    final aliases = <String>{};
    void matchNames(List<String> names) {
      if (names.any(
        (n) => n.length >= 2 && GlossaryEntry(n, '').appearsIn(question),
      )) {
        for (final name in names) {
          aliases.addAll(termsOf(name));
        }
      }
    }

    for (final c in knowledge.concepts) {
      matchNames([c.name, c.english, ...c.aliases]);
    }
    for (final term in glossary) {
      matchNames([term.term, term.translation]);
    }
    aliases.removeAll(terms);
    final hints = <int, int>{};
    for (final item in knowledge.items) {
      if (item.passage.paperId != paper.id) continue;
      final overlap = termsOf(item.text).intersection(terms).length;
      if (overlap == 0) continue;
      final page = item.passage.page;
      hints[page] = math.max(hints[page] ?? 0, overlap);
    }
    final methods = RegExp('方法|方案|模型|建模|仿真|如何|怎么|原理|假设|控制方程|实验|设置|测量|参数')
        .hasMatch(question);
    final methodHeading = RegExp(
      r'\b(methods?|methodology|model(?:ing|ling)?|equations?|experimental setup|boundary conditions?|formulation|simulation|assumptions?)\b',
      caseSensitive: false,
    );
    final conclusion = RegExp(
      r'(?:^|\n)\s*(?:[IVX\d.]+\s+)?(?:abstract|discussion|results|conclusions?|摘要|结果|结论|讨论)\b',
      caseSensitive: false,
    );
    final equationNumbers = RegExp(
      r'(?:式|公式|eq\.?|equation)\s*[(（]?\s*(\d{1,4})',
      caseSensitive: false,
    ).allMatches(question).map((n) => n[1]!).toSet();
    final balance = RegExp(
      r'\b(?:balance|conservation|governing equations?|boundary conditions?|constitutive|assume(?:d)? that)\b|守恒|方程|平衡|边界条件|本构',
      caseSensitive: false,
    );
    final numberedFormula = RegExp(r'\(\d{1,3}[a-z]?\)|（\d{1,3}）');
    final parameter = RegExp(
      r'\b(?:measured|selected|determined|adopted|used|chosen|assumed|estimated|calibrated)\b|取值|选取|测得|采用|设为',
      caseSensitive: false,
    );
    final quantity = RegExp(
      r'\d+(?:\.\d+)?\s*(?:[a-zA-Z]{1,5}/[a-zA-Z]|%|[mµμkMGT]?Pa\b|[kmµμ]?m\b|°[CF])',
    );
    final score = <int, double>{};
    for (final (i, p) in segments.indexed) {
      final exact = pages.contains(p.page);
      final own = termsOf(p.quote);
      final matched = own.intersection(terms).length;
      final synonyms = own.intersection(aliases).length;
      score[i] =
          (exact ? 500.0 : 0) +
          (equationNumbers.any(
                (n) => p.quote.contains('($n)') || p.quote.contains('（$n）'),
              )
              ? 300
              : 0) +
          20 * math.min(8, matched) +
          9 * math.min(5, synonyms) +
          11 * math.min(4, hints[p.page] ?? 0) +
          (methods &&
                  balance.hasMatch(p.quote) &&
                  numberedFormula.hasMatch(p.quote)
              ? 22
              : 0) +
          (methods && parameter.hasMatch(p.quote) && quantity.hasMatch(p.quote)
              ? 18
              : 0) +
          (related.contains(p.page) ? 16 : 0) +
          (methods && methodHeading.hasMatch(p.quote) ? 12 : 0) +
          (p.page == paper.lastPage ? 7 : 0) +
          (conclusion.hasMatch(p.quote) ? 6 : 0) +
          (i == 0 ? 5 : 0);
    }
    final ranked = score.keys.toList()
      ..sort((i, j) {
        final order = score[j]!.compareTo(score[i]!);
        return order == 0 ? i.compareTo(j) : order;
      });
    final kept = <int>{};
    var remaining = budget;
    void take(int i) {
      if (i < 0 || i >= segments.length || kept.contains(i)) return;
      final cost = segments[i].quote.length + 64;
      if (cost <= remaining) {
        remaining -= cost;
        kept.add(i);
      }
    }

    // Prioritise explicit questions, keep context around strong matches, then
    // distribute remaining space across the document instead of truncating it.
    for (final i in ranked) {
      if (score[i]! <= 0 || remaining < budget ~/ 5) break;
      take(i);
      if (score[i]! >= 40) {
        take(i - 1);
        take(i + 1);
      }
    }
    if (remaining > 0) {
      final slots = math.max(2, remaining ~/ 950);
      for (var i = 0; i < slots; i++) {
        take((i * (segments.length - 1) / (slots - 1)).round());
      }
    }
    for (final i in ranked) {
      if (remaining < 65) break;
      take(i);
    }
    return [for (final i in kept.toList()..sort()) segments[i]];
  }
}
