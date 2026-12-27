import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/messages.dart';
import '../data/answer_excerpt.dart';
import '../data/tex_syntax.dart';
import '../model/model.dart';
import '../state/library.dart';
import '../ui/ui.dart';
import 'academic_math.dart';
import 'answer_excerpt_selection.dart';
import 'answer_selection.dart';
import 'answer_timeline.dart';
import 'blocks.dart';
import 'open.dart';

/// A numbered evidence citation (`[1]`, `[2]`...) referenced inside an AI Q&A
/// answer, carrying both the target [Passage] and optional [Paper] metadata.
@immutable
class AcademicCitation {
  const AcademicCitation({
    required this.index,
    required this.passage,
    this.paper,
    this.summary = '',
    this.customLabel,
    this.customTooltip,
  });

  final int index;
  final Passage passage;
  final Paper? paper;
  final String summary;
  final String? customLabel;
  final String? customTooltip;

  String get shortBadgeLabel {
    if (paper != null) {
      return '[$index · ${paper!.id}]';
    }
    return '[$index · p.${passage.page}]';
  }

  String get singlePaperBadgeLabel => '[$index · 第${passage.page}页]';

  String get tooltipText {
    if (customTooltip != null) return customTooltip!;
    final buf = StringBuffer();
    if (paper != null) {
      final year = paper!.year != null ? ' (${paper!.year})' : '';
      buf.writeln('${paper!.id} · 《${paper!.title}》$year');
      if (paper!.authorLine.isNotEmpty) {
        buf.writeln('${paper!.authorLine} · 第 ${passage.page} 页');
      } else {
        buf.writeln('第 ${passage.page} 页');
      }
    } else {
      buf.writeln(
        '第 ${passage.page} 页${passage.section.isEmpty ? "" : " · ${passage.section}"}',
      );
    }
    if (summary.trim().isNotEmpty) {
      buf.writeln('要点：${_clip(summary, 110)}');
    }
    if (passage.quote.trim().isNotEmpty) {
      buf.write('原文：“${_clip(passage.quote, 140)}”');
    }
    return buf.toString().trim();
  }

  static String _clip(String s, int max) {
    final clean = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= max ? clean : '${clean.substring(0, max)}…';
  }
}

/// Extracts all distinct 1-based citation numbers (`[1]`, `[1, 3]`, `[1-3]`,
/// `[1][2]`) that appear in [markdown].
Set<int> extractCitedIndices(String markdown, {int maxIndex = 64}) {
  final out = <int>{};
  final bracketRe = RegExp(r'\[(\d{1,2}(?:\s*[,，、\-–—~]\s*\d{1,2})*)\]');
  for (final part in academicParts(markdown)) {
    if (part.math || part.codeLanguage != null) continue;
    for (final m in bracketRe.allMatches(withoutInlineMathOrCode(part.text))) {
      final inner = m.group(1)!;
      for (final n in _expandNumberSpec(inner, maxIndex: maxIndex)) {
        out.add(n);
      }
    }
  }
  return out;
}

List<int> _expandNumberSpec(String spec, {int maxIndex = 64}) {
  final result = <int>[];
  for (final part in spec.split(RegExp(r'[,，、]'))) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) {
      continue;
    }
    final rangeMatch = RegExp(r'^(\d{1,6})\s*[\-–—~]\s*(\d{1,6})$')
        .firstMatch(trimmed);
    if (rangeMatch != null) {
      final start = int.parse(rangeMatch.group(1)!);
      final end = int.parse(rangeMatch.group(2)!);
      if (start >= 1 &&
          end >= start &&
          end <= maxIndex &&
          (end - start) <= 12) {
        for (var i = start; i <= end; i++) {
          result.add(i);
        }
      }
    } else {
      final v = int.tryParse(trimmed);
      if (v != null && v >= 1 && v <= maxIndex) {
        result.add(v);
      }
    }
  }
  return result;
}

/// Normalizes light inline LaTeX math (`$...$` / `\(...\)`) into clean readable
/// scientific Unicode so formulas like `$\dot{m}$`, `$\chi = 0.048$`, `$10^{-5}$`,
/// `$\mathrm{kg/(m^2\cdot s)}$` render crisply without raw backslashes.
String beautifyInlineLatex(String raw) {
  var s = raw.trim();
  s = s.replaceAllMapped(
    RegExp(r'\\(?:mathrm|text|mathbf|mathit|operatorname)\{([^{}]*)\}'),
    (m) => m.group(1) ?? '',
  );
  s = s.replaceAllMapped(
    RegExp(r'\\dot\{([A-Za-z])\}'),
    (m) => '${m.group(1)}\u0307',
  );
  s = s.replaceAllMapped(
    RegExp(r'\\bar\{([A-Za-z])\}'),
    (m) => '${m.group(1)}\u0304',
  );
  s = s.replaceAllMapped(
    RegExp(r'\\frac\{([^{}]+)\}\{([^{}]+)\}'),
    (m) => '(${m.group(1)})/(${m.group(2)})',
  );
  const replacements = <String, String>{
    r'\cdot': '·',
    r'\times': '×',
    r'\pm': '±',
    r'\mp': '∓',
    r'\approx': '≈',
    r'\sim': '~',
    r'\neq': '≠',
    r'\ne': '≠',
    r'\leq': '≤',
    r'\le': '≤',
    r'\geq': '≥',
    r'\ge': '≥',
    r'\ll': '≪',
    r'\gg': '≫',
    r'\to': '→',
    r'\rightarrow': '→',
    r'\infty': '∞',
    r'\partial': '∂',
    r'\nabla': '∇',
    r'\Delta': 'Δ',
    r'\alpha': 'α',
    r'\beta': 'β',
    r'\gamma': 'γ',
    r'\delta': 'δ',
    r'\epsilon': 'ε',
    r'\varepsilon': 'ε',
    r'\zeta': 'ζ',
    r'\eta': 'η',
    r'\theta': 'θ',
    r'\kappa': 'κ',
    r'\lambda': 'λ',
    r'\mu': 'μ',
    r'\nu': 'ν',
    r'\xi': 'ξ',
    r'\pi': 'π',
    r'\rho': 'ρ',
    r'\sigma': 'σ',
    r'\tau': 'τ',
    r'\phi': 'φ',
    r'\varphi': 'φ',
    r'\chi': 'χ',
    r'\psi': 'ψ',
    r'\omega': 'ω',
    r'\Omega': 'Ω',
    r'\%': '%',
    r'\_': '_',
    r'\,': ' ',
    r'\;': ' ',
    r'\quad': '  ',
  };
  replacements.forEach((k, v) => s = s.replaceAll(k, v));
  s = s.replaceAll('{', '').replaceAll('}', '');
  return s;
}

/// Opens a rich floating preview dialog for a clicked [AcademicCitation], with
/// 1-click actions to jump directly to the PDF page/quote or open the paper's
/// full details & reconstructed deep notes.
Future<void> showCitationInspectorDialog(
  BuildContext context,
  WidgetRef ref,
  AcademicCitation citation,
) {
  final navCtx = rootNavigatorKey.currentContext ?? context;
  return showFloatingDialog<void>(
    context: navCtx,
    child: _CitationInspectorDialog(citation: citation),
  );
}

class _CitationInspectorDialog extends ConsumerWidget {
  const _CitationInspectorDialog({required this.citation});

  final AcademicCitation citation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.colorScheme;
    final paper =
        citation.paper ??
        ref.watch(
          libraryProvider.select((lib) => lib.papers[citation.passage.paperId]),
        );
    final title = paper?.title ?? citation.passage.paperId;
    final metaParts = <String>[
      if (paper != null && paper.id.isNotEmpty) paper.id,
      if (paper != null && paper.authorLine.isNotEmpty) paper.authorLine,
      if (paper?.year != null) '${paper!.year}',
      if (paper != null && paper.venue.isNotEmpty) paper.venue,
      '第 ${citation.passage.page} 页',
      if (citation.passage.section.isNotEmpty) citation.passage.section,
    ];

    return AlertDialog(
      title: '引用依据 [${citation.index}]',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (paper != null)
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              showPaper(context, ref, paper.id);
            },
            child: const Text('文献详情与笔记'),
          ),
        if (paper != null && paper.hasFile)
          FilledButton(
            onPressed: () {
              Navigator.of(context).pop();
              readPaper(context, ref, paper.id, passage: citation.passage);
            },
            child: Text('打开 PDF 第 ${citation.passage.page} 页'),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                title,
                style: AppTextStyle.headline.of(context, emphasized: true),
              ),
              Text(
                metaParts.join(' · '),
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
              if (paper != null && paper.summary.trim().isNotEmpty)
                DecoratedBox(
                  decoration: ShapeDecoration(
                    color: SurfaceLevel.page.colorOf(scheme),
                    shape: AppShape.all(ReadingLayout.insetRadius),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          '该文献核心概述',
                          style: AppTextStyle.caption1.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                        Text(
                          paper.summary.trim(),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(height: 1.45),
                        ),
                      ],
                    ),
                  ),
                ),
              if (citation.summary.trim().isNotEmpty)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      '本处引用知识点',
                      style: AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.primary),
                    ),
                    Text(
                      citation.summary.trim(),
                      style: AppTextStyle.subheadline
                          .of(context)
                          .copyWith(height: 1.45),
                    ),
                  ],
                ),
              if (citation.passage.quote.trim().isNotEmpty)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(12),
                    border: Border(
                      left: BorderSide(color: scheme.primary, width: 3.5),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(ReadingLayout.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 6,
                      children: [
                        Row(
                          children: [
                            Text(
                              '原文逐字引句（第 ${citation.passage.page} 页）',
                              style: AppTextStyle.caption1
                                  .of(context, emphasized: true)
                                  .copyWith(color: scheme.onSurfaceVariant),
                            ),
                            const Spacer(),
                            TextAction(
                              '复制引句',
                              onPressed: () => unawaited(
                                copyText(
                                  '“${citation.passage.quote}”（${paper?.shortName ?? citation.passage.paperId}，第 ${citation.passage.page} 页）',
                                ),
                              ),
                            ),
                          ],
                        ),
                        SelectableText(
                          citation.passage.quote.trim(),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(height: 1.5),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pure-Flutter rich academic Markdown renderer supporting:
/// - Headings (`#`..`####`), **bold**, *italic*, `inline code`, `$LaTeX$` math,
///   bulleted & numbered lists, blockquotes (`>`), fenced code/formula blocks,
///   Markdown tables, and clickable `[1]`, `[1, 3]`, `[1-3]` citation pills
///   + direct library paper ID pills (e.g. `[F06]`, `F06` when [knownPapers] is given).
class AcademicMarkdown extends ConsumerStatefulWidget {
  const AcademicMarkdown({
    super.key,
    required this.data,
    this.citations = const {},
    this.knownPapers = const {},
    this.namesPaperInBadge = true,
    this.onTapCitation,
    this.onExcerpt,
    this.baseStyle,
  });

  final String data;
  final Map<int, AcademicCitation> citations;
  final Map<String, Paper> knownPapers;

  /// When `true` (cross-paper Q&A), badges display `[1 · F06]`.
  /// When `false` (single-paper PDF Reader Q&A), badges display `[1 · 第6页]`.
  final bool namesPaperInBadge;

  /// Custom handler when a `[1]` badge is tapped. Defaults to:
  /// - Jumping directly to the PDF page when inside `ReaderScope` for that paper,
  /// - Opening [showCitationInspectorDialog] otherwise.
  final void Function(AcademicCitation citation)? onTapCitation;
  final ValueChanged<AnswerExcerpt>? onExcerpt;
  final TextStyle? baseStyle;

  @override
  ConsumerState<AcademicMarkdown> createState() => _AcademicMarkdownState();
}

class _AcademicMarkdownState extends ConsumerState<AcademicMarkdown> {
  final List<TapGestureRecognizer> _recognizers = [];
  String? _selectedText;
  ExcerptCapture? _capture;

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(AcademicMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) {
      for (final r in _recognizers) {
        r.dispose();
      }
      _recognizers.clear();
    }
  }

  void _handleCitationTap(AcademicCitation c) {
    if (widget.onTapCitation != null) {
      widget.onTapCitation!(c);
      return;
    }
    final reader = ReaderScope.maybeOf(context);
    if (reader != null && reader.paperId == c.passage.paperId) {
      reader.jump(passage: c.passage, page: c.passage.page);
      return;
    }
    unawaited(showCitationInspectorDialog(context, ref, c));
  }

  void _handlePaperIdTap(Paper paper) {
    final reader = ReaderScope.maybeOf(context);
    if (reader != null && reader.paperId == paper.id) {
      return;
    }
    showPaper(context, ref, paper.id);
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();

    final held = _selectedText;
    final blocks = held != null && widget.data.startsWith(held)
        ? [
            ..._parseBlocks(held),
            ..._parseBlocks(widget.data.substring(held.length)),
          ]
        : _parseBlocks(widget.data);
    if (blocks.isEmpty) {
      return const SizedBox.shrink();
    }

    final base =
        widget.baseStyle ??
        AppTextStyle.callout.of(context).copyWith(height: 1.62);

    final interactive = Overlay.maybeOf(context) != null;
    final capture = _capture = interactive && widget.onExcerpt != null
        ? ExcerptCapture()
        : null;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        for (final b in blocks)
          if (interactive)
            SelectionGroup(child: _buildBlock(context, b, base))
          else
            _buildBlock(context, b, base),
      ],
    );
    if (!interactive) return content;
    void changed(SelectedContent? selection) {
      if ((selection?.plainText ?? '').isNotEmpty) {
        AnswerTimeline.pause(context);
        _selectedText ??= widget.data;
      } else {
        final held = _selectedText;
        _selectedText = null;
        if (held != null && held != widget.data) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        }
      }
    }

    final child = SelectionGroup(separator: '\n\n', child: content);
    return capture == null
        ? SelectionArea(onSelectionChanged: changed, child: child)
        : AnswerSelection(
            capture: capture,
            onChanged: changed,
            onExcerpt: widget.onExcerpt!,
            child: child,
          );
  }

  Widget _rich(InlineSpan span, {String separator = '\n\n', Object? row}) {
    final child = Text.rich(span);
    return _capture?.watch(child, span: span, separator: separator, row: row) ??
        child;
  }

  static TextStyle _monoOf(BuildContext context) => AppTextStyle.footnote
      .of(context)
      .copyWith(
        fontFamily: 'Consolas',
        fontFamilyFallback: const [
          'SF Mono',
          'Menlo',
          'JetBrains Mono',
          'monospace',
        ],
      );

  Widget _buildBlock(BuildContext context, _MdBlock block, TextStyle base) {
    final scheme = context.colorScheme;
    switch (block) {
      case _HeadingBlock(:final level, :final text):
        final style = switch (level) {
          1 => AppTextStyle.title3.of(context, emphasized: true),
          2 => AppTextStyle.headline.of(context, emphasized: true),
          _ => AppTextStyle.subheadline.of(context, emphasized: true),
        };
        return Padding(
          padding: EdgeInsets.only(top: level <= 2 ? 6 : 3),
          child: _rich(_parseInline(context, text, style)),
        );

      case _ParagraphBlock(:final text):
        return _rich(_parseInline(context, text, base));

      case _QuoteBlock(:final lines):
        return DecoratedBox(
          decoration: BoxDecoration(
            color: SurfaceLevel.inset.colorOf(scheme),
            borderRadius: BorderRadius.circular(ReadingLayout.insetRadius),
            border: Border(
              left: BorderSide(
                color: scheme.primary.withValues(alpha: 0.65),
                width: 3,
              ),
            ),
          ),
          child: Padding(
            padding: ReadingLayout.denseRow,
            child: _rich(
              _parseInline(
                context,
                lines.join('\n'),
                base.copyWith(color: scheme.onSurface.withValues(alpha: 0.88)),
              ),
            ),
          ),
        );

      case _ListBlock(:final items):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 5,
          children: [
            for (final item in items)
              Padding(
                padding: EdgeInsets.only(left: item.indent * 14.0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    SizedBox(
                      width: item.orderedMarker != null ? 22 : 14,
                      child: Text(
                        item.orderedMarker ?? '•',
                        textAlign: item.orderedMarker != null
                            ? TextAlign.right
                            : TextAlign.center,
                        style: base.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _rich(
                        _parseInline(context, item.text, base),
                        separator: '\n',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );

      case _CodeBlock(:final language, :final code, :final isMath):
        if (isMath) {
          final equation = AcademicMath(
            source: code,
            style: AppTextStyle.headline.of(context),
            display: true,
          );
          return _capture?.watch(equation) ?? equation;
        }
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: SurfaceLevel.inset.colorOf(scheme),
            shape: AppShape.all(ReadingLayout.insetRadius),
          ),
          child: Padding(
            padding: ReadingLayout.inset,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 4,
              children: [
                SelectionContainer.disabled(
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          language.isEmpty ? '代码' : language,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.caption2
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                      TextAction(
                        '复制',
                        onPressed: () => unawaited(copyText(code)),
                      ),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: _code(context, code),
                ),
              ],
            ),
          ),
        );

      case _TableBlock(:final headers, :final rows):
        // A TeX radical or matrix needs a real layout pass. Never ask it to
        // predict its intrinsic width while measuring the rest of the table.
        final formulaColumns = <int, TableColumnWidth>{};
        for (final row in [headers, ...rows]) {
          for (final (i, text) in row.indexed) {
            if (text.contains(r'$') || text.contains(r'\(')) {
              final size = MediaQuery.textScalerOf(context).scale(13);
              final estimate = (38 + text.length * size * 0.42).clamp(
                116.0,
                280.0,
              );
              final old = formulaColumns[i];
              if (old is! FixedColumnWidth || old.value < estimate) {
                formulaColumns[i] = FixedColumnWidth(estimate);
              }
            }
          }
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: SurfaceLevel.inset.colorOf(scheme),
              shape: AppShape.all(ReadingLayout.insetRadius),
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Table(
                columnWidths: formulaColumns,
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                defaultColumnWidth: const IntrinsicColumnWidth(),
                border: TableBorder(
                  horizontalInside: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                children: [
                  if (headers.isNotEmpty)
                    TableRow(
                      children: [
                        for (final (column, h) in headers.indexed)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 280),
                              child: _rich(
                                _parseInline(
                                  context,
                                  h,
                                  AppTextStyle.footnote.of(
                                    context,
                                    emphasized: true,
                                  ),
                                ),
                                separator: column == 0 ? '\n' : ' | ',
                              ),
                            ),
                          ),
                      ],
                    ),
                  for (final r in rows)
                    TableRow(
                      children: [
                        for (
                          var c = 0;
                          c < (headers.isNotEmpty ? headers.length : r.length);
                          c++
                        )
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 280),
                              child: _rich(
                                _parseInline(
                                  context,
                                  c < r.length ? r[c] : '',
                                  AppTextStyle.footnote.of(context),
                                ),
                                separator: c == 0 ? '\n' : ' | ',
                                row: r,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );

      case _RuleBlock():
        return Container(
          height: 1,
          margin: const EdgeInsets.symmetric(vertical: 4),
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        );
    }
  }

  // ---------------------------------------------------------------------------
  Widget _code(BuildContext context, String code) {
    final body = Text(
      code,
      softWrap: false,
      style: _monoOf(context).copyWith(fontSize: 12.5),
    );
    return _capture?.watch(body, fenced: true) ?? body;
  }

  // Inline Markdown + Citation Span Parser
  // ---------------------------------------------------------------------------

  static final RegExp _inlineTokenRe = RegExp(
    r'(\*\*(.+?)\*\*)'
    r'|(__([^_\n]+?)__)'
    r'|(`([^`\n]+?)`)'
    '|$inlineDollarPattern'
    '|$inlineParenthesisPattern'
    r'|(\[([^\[\]\n]+?)\]\((https?://[^\s\)]+)\))'
    r'|(\[(\d{1,6}(?:\s*[,，、\-–—~]\s*\d{1,6})*)\])'
    r'|(\[([A-Za-z]{1,3}\d{2,3}[A-Za-z]?)\])'
    r'|((?<!\*)\*([^*\s][^*\n]*?)\*(?!\*))',
    dotAll: true,
  );

  InlineSpan _parseInline(BuildContext context, String text, TextStyle style) {
    final scheme = context.colorScheme;
    final children = <InlineSpan>[];
    var cursor = 0;

    for (final m in _inlineTokenRe.allMatches(text)) {
      if (m.start > cursor) {
        children.add(
          TextSpan(
            text: text.substring(cursor, m.start).replaceAll(r'\$', r'$'),
          ),
        );
      }

      if (m.group(2) != null || m.group(4) != null) {
        // **bold** or __bold__
        final inner = (m.group(2) ?? m.group(4))!;
        children.add(
          _parseInline(
            context,
            inner,
            style.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      } else if (m.group(6) != null) {
        children.add(
          InlineCodeSpan(
            text: m.group(6),
            style: _monoOf(context).copyWith(
              fontSize: (style.fontSize ?? 14) * 0.9,
              backgroundColor: SurfaceLevel.inset.colorOf(scheme),
            ),
          ),
        );
      } else if (m.group(8) != null || m.group(10) != null) {
        final raw = (m.group(8) ?? m.group(10))!.trim();
        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: AcademicMath(source: raw, style: style),
          ),
        );
      } else if (m.group(12) != null && m.group(13) != null) {
        // [label](https://...)
        final label = m.group(12)!;
        final url = m.group(13)!;
        final rec = TapGestureRecognizer()
          ..onTap = () => unawaited(
            launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
          );
        _recognizers.add(rec);
        children.add(
          TextSpan(
            text: label,
            recognizer: rec,
            style: style.copyWith(
              color: scheme.primary,
              decoration: TextDecoration.underline,
            ),
          ),
        );
      } else if (m.group(15) != null) {
        // Citation bracket: [1], [1, 3], [1-3]
        final nums = _expandNumberSpec(m.group(15)!, maxIndex: 999999);
        var matchedAny = false;
        for (final n in nums) {
          final cit = widget.citations[n];
          if (cit != null) {
            matchedAny = true;
            children.add(_buildCitationBadgeSpan(context, cit));
          }
        }
        if (!matchedAny) {
          children.add(TextSpan(text: m.group(0)));
        }
      } else if (m.group(17) != null) {
        // Explicit paper ID bracket: [F06], [N013]
        final pid = m.group(17)!;
        final paper = widget.knownPapers[pid];
        if (paper != null) {
          children.add(_buildPaperBadgeSpan(context, paper));
        } else {
          children.add(TextSpan(text: m.group(0)));
        }
      } else if (m.group(19) != null) {
        // *italic*
        children.add(
          _parseInline(
            context,
            m.group(19)!,
            style.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      } else {
        children.add(TextSpan(text: m.group(0)));
      }

      cursor = m.end;
    }

    if (cursor < text.length) {
      children.add(
        TextSpan(text: text.substring(cursor).replaceAll(r'\$', r'$')),
      );
    }
    return TextSpan(style: style, children: children);
  }

  static Widget _maybeTooltip(
    BuildContext context, {
    required String message,
    required Widget child,
  }) => Overlay.maybeOf(context) != null
      ? Tooltip(message: message, child: child)
      : child;

  WidgetSpan _buildCitationBadgeSpan(
    BuildContext context,
    AcademicCitation citation,
  ) {
    final scheme = context.colorScheme;
    final label =
        citation.customLabel ??
        (widget.namesPaperInBadge
            ? citation.shortBadgeLabel
            : citation.singlePaperBadgeLabel);

    final badge = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: _maybeTooltip(
        context,
        message: citation.tooltipText,
        child: GestureDetector(
          onTap: () => _handleCitationTap(citation),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: scheme.primary.withValues(alpha: 0.13),
                shape: AppShape.full,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 1.5,
                ),
                child: Text(
                  label,
                  style: AppTextStyle.caption2
                      .of(context, emphasized: true)
                      .toTabular
                      .copyWith(color: scheme.primary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (_capture == null) {
      return WidgetSpan(alignment: PlaceholderAlignment.middle, child: badge);
    }
    final passage = citation.passage;
    return EvidenceSpan(
      evidence: MemoSource.passage(
        passage,
        widget.knownPapers[passage.paperId] ?? citation.paper,
      ),
      label: label,
      badge: badge,
    );
  }

  WidgetSpan _buildPaperBadgeSpan(BuildContext context, Paper paper) {
    final scheme = context.colorScheme;
    final year = paper.year != null ? ' (${paper.year})' : '';
    final badge = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: _maybeTooltip(
        context,
        message: '${paper.id} · 《${paper.title}》$year\n点击查看文献详情与深度笔记',
        child: GestureDetector(
          onTap: () => _handlePaperIdTap(paper),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                shape: AppShape.full,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 1.5,
                ),
                child: Text(
                  paper.id,
                  style: AppTextStyle.caption2
                      .of(context, emphasized: true)
                      .toTabular
                      .copyWith(color: scheme.primary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return _capture == null
        ? WidgetSpan(alignment: PlaceholderAlignment.middle, child: badge)
        : EvidenceSpan(
            evidence: MemoSource.paper(paper),
            label: paper.id,
            badge: badge,
          );
  }
}

// -----------------------------------------------------------------------------
// Block Markdown AST & Line Parser
// -----------------------------------------------------------------------------

sealed class _MdBlock {
  const _MdBlock();
}

class _HeadingBlock extends _MdBlock {
  const _HeadingBlock(this.level, this.text);
  final int level;
  final String text;
}

class _ParagraphBlock extends _MdBlock {
  const _ParagraphBlock(this.text);
  final String text;
}

class _QuoteBlock extends _MdBlock {
  const _QuoteBlock(this.lines);
  final List<String> lines;
}

class _ListItem {
  const _ListItem({required this.text, this.indent = 0, this.orderedMarker});
  final String text;
  final int indent;
  final String? orderedMarker;
}

class _ListBlock extends _MdBlock {
  const _ListBlock(this.items);
  final List<_ListItem> items;
}

class _CodeBlock extends _MdBlock {
  const _CodeBlock(this.language, this.code, {this.isMath = false});
  final String language;
  final String code;
  final bool isMath;
}

class _TableBlock extends _MdBlock {
  const _TableBlock(this.headers, this.rows);
  final List<String> headers;
  final List<List<String>> rows;
}

class _RuleBlock extends _MdBlock {
  const _RuleBlock();
}

List<_MdBlock> _parseBlocks(String raw) => [
  for (final part in academicParts(raw))
    if (part.math || part.codeLanguage != null)
      _CodeBlock(part.codeLanguage ?? '', part.text, isMath: part.math)
    else
      ..._parseProse(part.text),
];

List<_MdBlock> _parseProse(String raw) {
  final lines = raw.split('\n');
  final out = <_MdBlock>[];
  var i = 0;

  bool isTableDivider(String s) =>
      RegExp(r'^\s*\|?\s*:?-{2,}:?(?:\s*\|\s*:?-{2,}:?)+\s*\|?\s*$')
          .hasMatch(s);

  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    if (trimmed.isEmpty) {
      i++;
      continue;
    }

    // 2. Horizontal rule
    if (RegExp(r'^(?:-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
      out.add(const _RuleBlock());
      i++;
      continue;
    }

    // 3. Heading `# ...`
    final headingMatch = RegExp(r'^(#{1,4})\s+(.+)$').firstMatch(trimmed);
    if (headingMatch != null) {
      out.add(
        _HeadingBlock(
          headingMatch.group(1)!.length,
          headingMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // 4. Markdown Table (`| col | col |` followed by `|---|---|`)
    if (trimmed.contains('|') &&
        i + 1 < lines.length &&
        isTableDivider(lines[i + 1])) {
      final headers = splitAcademicRow(trimmed);
      i += 2;
      final rows = <List<String>>[];
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          lines[i].contains('|')) {
        rows.add(splitAcademicRow(lines[i]));
        i++;
      }
      out.add(_TableBlock(headers, rows));
      continue;
    }

    // 5. Blockquote `> ...`
    if (trimmed.startsWith('>')) {
      final qLines = <String>[];
      while (i < lines.length && lines[i].trim().startsWith('>')) {
        qLines.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
        i++;
      }
      out.add(_QuoteBlock(qLines));
      continue;
    }

    // 6. Bullet / Ordered List (`- `, `* `, `• `, `1. `, `1) `)
    final listRe = RegExp(r'^(\s*)(?:([-*•+])|(\d{1,3}[.)]))\s+(.+)$');
    final firstListMatch = listRe.firstMatch(line);
    if (firstListMatch != null) {
      final items = <_ListItem>[];
      while (i < lines.length) {
        final lm = listRe.firstMatch(lines[i]);
        if (lm != null) {
          final leadingSpaces = lm.group(1)!.length;
          items.add(
            _ListItem(
              indent: leadingSpaces ~/ 2,
              orderedMarker: lm.group(3),
              text: lm.group(4)!.trim(),
            ),
          );
          i++;
        } else if (lines[i].trim().isNotEmpty &&
            lines[i].startsWith('  ') &&
            items.isNotEmpty) {
          // Continuation line of current list item
          final prev = items.removeLast();
          items.add(
            _ListItem(
              indent: prev.indent,
              orderedMarker: prev.orderedMarker,
              text: '${prev.text} ${lines[i].trim()}',
            ),
          );
          i++;
        } else {
          break;
        }
      }
      out.add(_ListBlock(items));
      continue;
    }

    // 7. Normal paragraph (coalesce consecutive non-special lines)
    final pLines = <String>[trimmed];
    i++;
    while (i < lines.length) {
      final next = lines[i];
      final nt = next.trim();
      if (nt.isEmpty ||
          nt.startsWith('#') ||
          nt.startsWith('```') ||
          nt.startsWith(r'$$') ||
          nt.startsWith('>') ||
          RegExp(r'^(?:-{3,}|\*{3,}|_{3,})$').hasMatch(nt) ||
          listRe.hasMatch(next) ||
          (nt.contains('|') &&
              i + 1 < lines.length &&
              isTableDivider(lines[i + 1]))) {
        break;
      }
      pLines.add(nt);
      i++;
    }
    out.add(_ParagraphBlock(pLines.join('\n')));
  }

  return out;
}

/// Interactive literature citation card displayed beneath cross-paper or
/// single-paper AI Q&A answers so users can immediately see the cited paper's
/// full title, authors, year, key takeaway, and verbatim quote, and jump to its
/// details or exact PDF page in one click.
class AcademicCitationCard extends ConsumerWidget {
  const AcademicCitationCard({
    super.key,
    required this.citation,
    this.highlighted = false,
    this.showPaperHeader = true,
  });

  final AcademicCitation citation;
  final bool highlighted;
  final bool showPaperHeader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = context.colorScheme;
    final paper =
        citation.paper ??
        ref.watch(
          libraryProvider.select((lib) => lib.papers[citation.passage.paperId]),
        );
    final hasPdf = paper?.hasFile ?? false;

    return PressSurface(
      fill: highlighted
          ? scheme.primary.withValues(alpha: 0.06)
          : SurfaceLevel.card.colorOf(scheme),
      shape: AppShape.all(ReadingLayout.insetRadius),
      childFills: true,
      onPressed: () {
        if (hasPdf && paper != null) {
          readPaper(context, ref, paper.id, passage: citation.passage);
        } else if (paper != null) {
          showPaper(context, ref, paper.id);
        }
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(ReadingLayout.insetRadius),
          border: Border.all(
            color: highlighted
                ? scheme.primary.withValues(alpha: 0.35)
                : scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(ReadingLayout.gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: highlighted
                          ? scheme.primary
                          : scheme.primary.withValues(alpha: 0.14),
                      shape: AppShape.all(7),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      child: Text(
                        '[${citation.index}]',
                        style: AppTextStyle.caption2
                            .of(context, emphasized: true)
                            .toTabular
                            .copyWith(
                              color: highlighted
                                  ? scheme.onPrimary
                                  : scheme.primary,
                            ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: showPaperHeader && paper != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 2,
                            children: [
                              Text(
                                '${paper.id} · ${paper.title}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.footnote.of(
                                  context,
                                  emphasized: true,
                                ),
                              ),
                              Text(
                                [
                                  if (paper.authorLine.isNotEmpty)
                                    paper.authorLine,
                                  if (paper.year != null) '${paper.year}',
                                  if (paper.venue.isNotEmpty) paper.venue,
                                  if (!hasPdf) '第 ${citation.passage.page} 页',
                                  if (citation.passage.section.isNotEmpty)
                                    citation.passage.section,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.caption2
                                    .of(context)
                                    .toTabular
                                    .copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          )
                        : Text(
                            [
                              '第 ${citation.passage.page} 页',
                              if (citation.passage.section.isNotEmpty)
                                citation.passage.section,
                            ].join(' · '),
                            style: AppTextStyle.footnote.of(
                              context,
                              emphasized: true,
                            ),
                          ),
                  ),
                ],
              ),
              if (citation.summary.trim().isNotEmpty)
                Text(
                  citation.summary.trim(),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(height: 1.42),
                ),
              if (citation.passage.quote.trim().isNotEmpty)
                Text(
                  '“${citation.passage.quote.trim()}”',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant, height: 1.42),
                ),
              if (paper != null && (showPaperHeader || hasPdf))
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 4,
                  children: [
                    if (showPaperHeader)
                      TextAction(
                        '文献详情',
                        onPressed: () => showPaper(context, ref, paper.id),
                      ),
                    if (hasPdf)
                      TextAction(
                        '看第 ${citation.passage.page} 页',
                        onPressed: () => readPaper(
                          context,
                          ref,
                          paper.id,
                          passage: citation.passage,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
