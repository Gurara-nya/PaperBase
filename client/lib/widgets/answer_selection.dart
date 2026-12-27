import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Each logical block contributes one selection, so copying a range of
/// paragraphs preserves its line breaks. The framework otherwise concatenates
/// the text of adjacent render objects without separators.
class SelectionGroup extends StatefulWidget {
  const SelectionGroup({
    super.key,
    this.separator = '',
    this.probe,
    required this.child,
  });
  final SelectionProbe? probe;
  final String separator;
  final Widget child;
  @override
  State<SelectionGroup> createState() => _SelectionGroupState();
}

class _SelectionGroupState extends State<SelectionGroup> {
  final _delegate = _JoinedSelection();

  @override
  void dispose() {
    widget.probe?._delegate = null;
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _delegate.separator = widget.separator;
    widget.probe?._delegate = _delegate;
    return SelectionContainer(delegate: _delegate, child: widget.child);
  }
}

/// Read the current range on demand, before dismissing a selection. Paragraph
/// fragments report their offsets in the full paragraph. A formula or a badge
/// is a separate selectable with a local 0..1 range.
class SelectionProbe {
  _JoinedSelection? _delegate;
  String? get text => _delegate?.getSelectedContent()?.plainText;

  TextRange? range(List<int> widgets) {
    final delegate = _delegate;
    if (delegate == null) return null;
    int? left, right;
    var index = 0;
    for (final item in delegate.selectables) {
      final offset = item is _SourceBox ? widgets.elementAtOrNull(index++) : 0;
      final r = item.getSelection();
      if (offset == null || r == null || r.startOffset == r.endOffset) continue;
      final a = offset + r.startOffset;
      final b = offset + r.endOffset;
      final from = a < b ? a : b;
      final to = a > b ? a : b;
      if (left == null || left > from) left = from;
      if (right == null || right < to) right = to;
    }
    return left == null || right == null
        ? null
        : TextRange(start: left, end: right);
  }
}

class _JoinedSelection extends StaticSelectionContainerDelegate {
  String separator = '';
  @override
  SelectedContent? getSelectedContent() {
    if (separator.isEmpty) return super.getSelectedContent();
    final selected = <String>[
      for (final item in selectables)
        if (item.getSelectedContent() case final content?
            when content.plainText.isNotEmpty)
          content.plainText,
    ];
    return selected.isEmpty
        ? null
        : SelectedContent(plainText: selected.join(separator));
  }
}

/// Equations are not a linear run of text. Select each one as a single unit,
/// so a copied sentence contains the source instead of losing a denominator
/// or copying the painted symbols out of order.
class SelectableSource extends SingleChildRenderObjectWidget {
  const SelectableSource({
    super.key,
    required this.source,
    required Widget child,
  }) : super(child: child);
  final String source;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _SourceBox(source, DefaultSelectionStyle.of(context).selectionColor)
        ..registrar = SelectionContainer.maybeOf(context);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _SourceBox)
      ..source = source
      ..highlight = DefaultSelectionStyle.of(context).selectionColor
      ..registrar = SelectionContainer.maybeOf(context);
  }
}

class _SourceBox extends RenderProxyBox with Selectable, SelectionRegistrant {
  _SourceBox(this.source, this.highlight);
  String source;
  Color? highlight;
  final _selection = ValueNotifier(
    const SelectionGeometry(status: SelectionStatus.none, hasContent: true),
  );
  bool? _start, _end;
  LayerLink? _startLink, _endLink;
  bool get _selected => _start != null && _end != null && _start != _end;
  @override
  int get contentLength => 1;
  @override
  SelectionGeometry get value => _selection.value;
  @override
  List<Rect> get boundingBoxes => [Offset.zero & size];
  @override
  void addListener(VoidCallback listener) => _selection.addListener(listener);
  @override
  void removeListener(VoidCallback listener) =>
      _selection.removeListener(listener);

  @override
  SelectedContent? getSelectedContent() =>
      _selected ? SelectedContent(plainText: source) : null;

  @override
  SelectedContentRange? getSelection() => _start == null || _end == null
      ? null
      : SelectedContentRange(
          startOffset: _start! ? 1 : 0,
          endOffset: _end! ? 1 : 0,
        );

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    var result = SelectionResult.none;
    void move(bool isEnd, bool right) {
      if (isEnd) {
        _end = right;
      } else {
        _start = right;
      }
      result = right ? SelectionResult.next : SelectionResult.previous;
    }

    switch (event.type) {
      case SelectionEventType.clear:
        _start = null;
        _end = null;
      case SelectionEventType.selectAll:
      case SelectionEventType.selectWord:
      case SelectionEventType.selectParagraph:
        _start = false;
        _end = true;
      case SelectionEventType.startEdgeUpdate:
      case SelectionEventType.endEdgeUpdate:
        final position = globalToLocal(
          (event as SelectionEdgeUpdateEvent).globalPosition,
        );
        final edge = SelectionUtils.getResultBasedOnRect(
          Offset.zero & size,
          position,
        );
        move(
          event.type == SelectionEventType.endEdgeUpdate,
          edge == SelectionResult.next ||
              edge == SelectionResult.end && position.dx > size.width / 2,
        );
      case SelectionEventType.granularlyExtendSelection:
        final edge = event as GranularlyExtendSelectionEvent;
        move(edge.isEnd, edge.forward);
      case SelectionEventType.directionallyExtendSelection:
        final edge = event as DirectionallyExtendSelectionEvent;
        move(
          edge.isEnd,
          edge.direction == SelectionExtendDirection.forward ||
              edge.direction == SelectionExtendDirection.nextLine,
        );
    }
    SelectionPoint? point(bool? right) => right == null
        ? null
        : SelectionPoint(
            localPosition: Offset(right ? size.width : 0, size.height),
            lineHeight: size.height,
            handleType: right
                ? TextSelectionHandleType.right
                : TextSelectionHandleType.left,
          );
    _selection.value = SelectionGeometry(
      hasContent: true,
      status: _selected
          ? SelectionStatus.uncollapsed
          : _start == null && _end == null
          ? SelectionStatus.none
          : SelectionStatus.collapsed,
      startSelectionPoint: point(_start),
      endSelectionPoint: point(_end),
      selectionRects: _selected ? boundingBoxes : const [],
    );
    markNeedsPaint();
    return result;
  }

  @override
  bool get alwaysNeedsCompositing => _startLink != null || _endLink != null;
  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (startHandle == _startLink && endHandle == _endLink) return;
    _startLink = startHandle;
    _endLink = endHandle;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_selected) {
      context.canvas.drawRect(
        offset & size,
        Paint()..color = highlight ?? const Color(0x55328DFB),
      );
    }
    super.paint(context, offset);
    void handle(LayerLink? link, SelectionPoint? point) {
      if (link != null && point != null) {
        context.pushLayer(
          LeaderLayer(link: link, offset: offset + point.localPosition),
          (_, _) {},
          Offset.zero,
        );
      }
    }

    handle(_startLink, value.startSelectionPoint);
    handle(_endLink, value.endSelectionPoint);
  }

  @override
  void dispose() {
    registrar = null;
    _selection.dispose();
    super.dispose();
  }
}
