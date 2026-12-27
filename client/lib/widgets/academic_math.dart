import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart' as tex;

import '../app/messages.dart';
import '../data/tex_syntax.dart';
import '../ui/ui.dart';
import 'answer_selection.dart';
import 'answer_timeline.dart';

/// A real TeX box, with the untouched source always available. Long
/// expressions can pan independently of the vertical conversation.
class AcademicMath extends StatefulWidget {
  const AcademicMath({
    super.key,
    required this.source,
    required this.style,
    this.display = false,
  });
  final String source;
  final TextStyle style;
  final bool display;

  @override
  State<AcademicMath> createState() => _AcademicMathState();
}

class _AcademicMathState extends State<AcademicMath> {
  bool _sourceMode = false;
  bool _copied = false;
  Timer? _reset;
  late Widget _equation;

  @override
  void initState() {
    super.initState();
    _equation = _buildEquation();
  }

  @override
  void didUpdateWidget(AcademicMath oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source ||
        widget.display != oldWidget.display ||
        widget.style != oldWidget.style) {
      if (widget.source != oldWidget.source) _sourceMode = false;
      _equation = _buildEquation();
    }
  }

  void _copy() async {
    final source = widget.source;
    if (!widget.display) {
      await copyText(source, message: '已复制 LaTeX 公式');
      return;
    }
    await Clipboard.setData(ClipboardData(text: source));
    if (!mounted || widget.source != source) return;
    _reset?.cancel();
    setState(() => _copied = true);
    _reset = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Widget _buildEquation() {
    final style = widget.style;
    final display = widget.display;
    final source = widget.source;
    Widget fallback() => Text(
      source,
      style: style.copyWith(fontFamily: 'Consolas', height: 1.45),
      softWrap: false,
    );
    // A malformed or oversized fragment should not blank the whole answer.
    if (source.length > 8192 ||
        RegExp(
          r'\\(?:def|gdef|newcommand|renewcommand|includegraphics|href|htmlClass)\b',
        ).hasMatch(source)) {
      return fallback();
    }
    return tex.Math.tex(
      mathForDisplay(source),
      mathStyle: display || source.contains(r'\frac')
          ? tex.MathStyle.display
          : tex.MathStyle.text,
      // WidgetSpan already scales its child with the containing paragraph.
      textScaleFactor: display ? null : 1.0,
      textStyle: style.copyWith(
        fontSize: display ? 19.0 : (style.fontSize ?? 15.0).clamp(15.0, 28.0),
        fontWeight: FontWeight.normal,
      ),
      settings: tex.TexParserSettings(
        displayMode: display,
        maxExpand: 500,
        strict: tex.Strict.ignore,
      ),
      onErrorFallback: (_) => fallback(),
    );
  }

  Widget _pan(Widget child) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(
      scrollbars: false,
      dragDevices: {
        ...ScrollConfiguration.of(context).dragDevices,
        PointerDeviceKind.mouse,
      },
    ),
    child: SingleChildScrollView(
      primary: false,
      scrollDirection: Axis.horizontal,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final source = widget.source;
    final expression = SelectableSource(
      source: widget.display ? r'\[' + source + r'\]' : r'$' + source + r'$',
      child: Semantics(
        label: '公式 $source',
        excludeSemantics: true,
        child: SelectionContainer.disabled(child: _pan(_equation)),
      ),
    );
    if (!widget.display) {
      final body = GestureDetector(
        onTap: _copy,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: expression,
          ),
        ),
      );
      return Overlay.maybeOf(context) == null
          ? body
          : Tooltip(message: '点击复制公式 · $source', child: body);
    }
    final caption = AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.inset.colorOf(scheme).withValues(alpha: 0.60),
        shape: AppShape.all(ReadingLayout.insetRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectionContainer.disabled(
              child: Row(
                children: [
                  Expanded(child: Text('LaTeX', style: caption)),
                  IconButton(
                    tooltip: _sourceMode ? '显示公式' : '查看 LaTeX 源码',
                    icon: GlyphIcon(
                      _sourceMode ? AppGlyphs.eye : AppGlyphs.code,
                      size: 17,
                      color: scheme.onSurfaceVariant,
                    ),
                    onPressed: () {
                      AnswerTimeline.pause(context);
                      setState(() => _sourceMode = !_sourceMode);
                    },
                  ),
                  IconButton(
                    tooltip: '复制 LaTeX',
                    icon: SpringSwap(
                      resizes: false,
                      alignment: Alignment.center,
                      child: GlyphIcon(
                        _copied ? AppGlyphs.check : AppGlyphs.copy,
                        key: ValueKey(_copied),
                        size: 16,
                        color: _copied
                            ? scheme.success
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    onPressed: _copy,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6, top: 2, bottom: 4),
              child: SpringSwap(
                alignment: Alignment.center,
                child: _sourceMode
                    ? Text(
                        source,
                        key: const ValueKey('latex'),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(fontFamily: 'Consolas', height: 1.55),
                      )
                    : Align(key: const ValueKey('math'), child: expression),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
