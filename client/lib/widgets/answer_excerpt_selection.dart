import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/widgets.dart';

import '../data/answer_excerpt.dart';
import '../model/model.dart';
import '../ui/ui.dart';
import 'academic_math.dart';
import 'answer_selection.dart';
import 'blocks.dart';
import 'plate.dart';

/// Keep the evidence attached to the badge, independent of its abbreviation
/// and of any other occurrence of the same words in the answer.
class EvidenceSpan extends WidgetSpan {
  EvidenceSpan({
    required this.evidence,
    required String label,
    required Widget badge,
  }) : super(
         alignment: PlaceholderAlignment.middle,
         child: SelectableSource(
           source: label,
           child: SelectionContainer.disabled(child: badge),
         ),
       );
  final MemoSource evidence;
}

class InlineCodeSpan extends TextSpan {
  const InlineCodeSpan({required super.text, required super.style});
}

typedef _Piece = ({
  SelectionProbe probe,
  InlineSpan? span,
  String separator,
  bool fenced,
  Object? row,
});

/// A paragraph, table cell, or list item. Only walk the spans when the user
/// asks for an excerpt, never for every token streamed by the model.
class ExcerptCapture {
  final _parts = <_Piece>[];

  Widget watch(
    Widget child, {
    InlineSpan? span,
    String separator = '\n\n',
    bool fenced = false,
    Object? row,
  }) {
    final probe = SelectionProbe();
    _parts.add((
      probe: probe,
      span: span,
      separator: separator,
      fenced: fenced,
      row: row,
    ));
    return SelectionGroup(probe: probe, child: child);
  }

  AnswerExcerpt? read() {
    final runs = <ExcerptRun>[];
    final rowSources = <MemoSource>[];
    var rowStart = 0;
    Object? previous;
    void finishRow() {
      if (runs.length > rowStart) {
        for (final source in rowSources) {
          if (!runs
              .skip(rowStart)
              .any((r) => r.source?.sameLocation(source) ?? false)) {
            runs.add(ExcerptRun.reference(source));
          }
        }
      }
      rowSources.clear();
      rowStart = runs.length;
    }

    for (final (:probe, :span, :separator, :fenced, :row) in _parts) {
      if (!identical(previous, row)) {
        finishRow();
        previous = row;
      }
      // A source-only table cell describes this row, even when only an
      // adjacent value was selected. Never borrow prose from another cell.
      if (row != null && span != null) {
        final evidence = <MemoSource>[];
        final onlySources = span.visitChildren((s) {
          if (s is EvidenceSpan) {
            evidence.add(s.evidence);
            return true;
          }
          return s is TextSpan && (s.text ?? '').trim().isEmpty;
        });
        if (onlySources) rowSources.addAll(evidence);
      }
      final text = probe.text;
      if (text == null || text.isEmpty) continue;
      final List<ExcerptRun> part;
      if (span == null) {
        part = [ExcerptRun.text(fenced ? '```\n$text\n```' : text)];
      } else {
        final fragments = <ExcerptRun>[];
        span.visitChildren((item) {
          if (item is EvidenceSpan) {
            fragments.add(ExcerptRun.reference(item.evidence));
          } else if (item is WidgetSpan && item.child is AcademicMath) {
            final equation = item.child as AcademicMath;
            fragments.add(ExcerptRun.math(r'$' + equation.source + r'$'));
          } else if (item is TextSpan && item.text != null) {
            fragments.add(
              item is InlineCodeSpan
                  ? ExcerptRun.code(item.text!)
                  : ExcerptRun.text(item.text!),
            );
          }
          return true;
        });
        final row = ExcerptLine(fragments);
        final range = probe.range(row.widgets);
        part = range == null
            ? [ExcerptRun.text(text)]
            : row.pick(range.start, range.end);
      }
      if (part.isEmpty) continue;
      if (runs.isNotEmpty) runs.add(ExcerptRun.text(separator));
      runs.addAll(part);
    }
    finishRow();
    final excerpt = AnswerExcerpt(runs);
    return excerpt.isEmpty ? null : excerpt;
  }
}

class AnswerSelection extends StatefulWidget {
  const AnswerSelection({
    super.key,
    required this.capture,
    required this.onExcerpt,
    required this.onChanged,
    required this.child,
  });
  final ExcerptCapture capture;
  final ValueChanged<AnswerExcerpt> onExcerpt;
  final ValueChanged<SelectedContent?> onChanged;
  final Widget child;
  @override
  State<AnswerSelection> createState() => _AnswerSelectionState();
}

class _AnswerSelectionState extends State<AnswerSelection> {
  final _portal = OverlayPortalController();
  AnswerExcerpt? _mouseSelection;
  Offset? _start;
  Offset _anchor = Offset.zero;
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_hide);
      _scroll = scroll;
      _scroll?.addListener(_hide);
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_hide);
    super.dispose();
  }

  void _hide() {
    if (mounted && _portal.isShowing) _portal.hide();
  }

  void _save(SelectableRegionState owner, AnswerExcerpt? snapshot) {
    final clip = widget.capture.read() ?? snapshot;
    if (clip == null) return;
    _hide();
    owner.hideToolbar();
    owner.clearSelection();
    widget.onExcerpt(clip);
  }

  Widget _menu(BuildContext context, SelectableRegionState owner) {
    final clip = widget.capture.read();
    return TextSelectionMenu(
      owner: owner.context,
      anchors: owner.contextMenuAnchors,
      buttonItems: owner.contextMenuButtonItems,
      afterCopy: clip == null
          ? null
          : (
              glyph: PaperGlyphs.note,
              label: '添加到笔记',
              run: () => _save(owner, clip),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      contextMenuBuilder: _menu,
      onSelectionChanged: (selection) {
        widget.onChanged(selection);
        if (_portal.isShowing && (selection?.plainText.isEmpty ?? true)) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _hide());
        }
      },
      child: Builder(
        builder: (inner) {
          final region = inner
              .findAncestorStateOfType<SelectableRegionState>()!;
          return OverlayPortal(
            controller: _portal,
            overlayChildBuilder: (_) {
              final clip = _mouseSelection;
              if (clip == null) return const SizedBox.shrink();
              return CustomSingleChildLayout(
                delegate: _ToolbarPosition(_anchor),
                child: TapRegion(
                  groupId: SelectableRegion,
                  onTapOutside: (_) => _hide(),
                  child: SelectionContainer.disabled(
                    child: SpringBuilder(
                      value: 1,
                      from: 0,
                      spring: Springs.size,
                      builder: (_, v, child) => Opacity(
                        opacity: v.clamp(0, 1),
                        child: Transform.translate(
                          offset: Offset(0, 5 * (1 - v)),
                          child: child,
                        ),
                      ),
                      child: Plate(
                        radius: null,
                        padding: const EdgeInsets.all(4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextAction(
                              '复制',
                              onPressed: () {
                                _hide();
                                region.contextMenuButtonItems
                                    .where(
                                      (item) =>
                                          item.type ==
                                          ContextMenuButtonType.copy,
                                    )
                                    .firstOrNull
                                    ?.onPressed
                                    ?.call();
                              },
                            ),
                            Container(
                              height: 16,
                              width: 1,
                              color: context.colorScheme.outlineVariant,
                            ),
                            TextAction(
                              '添加到笔记',
                              onPressed: () => _save(region, clip),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
            child: Listener(
              onPointerDown: (e) {
                _hide();
                _start =
                    e.kind == PointerDeviceKind.mouse &&
                        e.buttons == kPrimaryButton
                    ? e.position
                    : null;
              },
              onPointerCancel: (_) => _start = null,
              onPointerUp: (e) {
                final start = _start;
                _start = null;
                if (start == null || (e.position - start).distance < 4) return;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  _mouseSelection = widget.capture.read();
                  if (_mouseSelection == null) return;
                  final box =
                      Overlay.of(context).context.findRenderObject()
                          as RenderBox;
                  _anchor = box.globalToLocal(e.position);
                  _portal.show();
                });
                WidgetsBinding.instance.ensureVisualUpdate();
              },
              child: widget.child,
            ),
          );
        },
      ),
    );
  }
}

class _ToolbarPosition extends SingleChildLayoutDelegate {
  const _ToolbarPosition(this.anchor);
  final Offset anchor;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(8));
  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final below = anchor.dy + 22;
    final top = below + childSize.height + 12 < size.height
        ? below
        : anchor.dy - childSize.height - 22;
    return Offset(
      (anchor.dx - childSize.width / 2)
          .clamp(8, math.max(8.0, size.width - childSize.width - 8))
          .toDouble(),
      top
          .clamp(8, math.max(8.0, size.height - childSize.height - 8))
          .toDouble(),
    );
  }

  @override
  bool shouldRelayout(_ToolbarPosition old) => old.anchor != anchor;
}
