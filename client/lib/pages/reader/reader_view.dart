import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app/messages.dart';
import '../../data/settings.dart';
import '../../model/model.dart';
import '../../state/state.dart';
import '../../ui/ui.dart';
import '../../widgets/empty.dart';
import '../../widgets/paper_actions.dart';
import '../../widgets/plate.dart';
import '../notes/memo_actions.dart';
import 'reader_bar.dart';
import 'reader_controller.dart';
import 'reader_selection.dart';
import 'reader_sizing.dart';

/// How a page is recolored, as a color matrix.
const _paperTint = <double>[
  1, 0, 0, 0, 0, //
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];
const _sepiaTint = <double>[
  0.97, 0, 0, 0, 0, //
  0, 0.925, 0, 0, 0,
  0, 0, 0.83, 0, 0,
  0, 0, 0, 1, 0,
];

/// Light and dark trade places while hues stay, on a gray instead of black.
const _darkTint = <double>[
  0.4707, -1.1726, -0.1181, 0, 238, //
  -0.3493, -0.3526, -0.1181, 0, 238,
  -0.3493, -1.1726, 0.7019, 0, 238,
  0, 0, 0, 1, 0,
];

class _TintTween extends Tween<List<double>> {
  _TintTween({required List<double> super.end});

  @override
  List<double> lerp(double t) => [
    for (var i = 0; i < 20; i++) begin![i] + (end![i] - begin![i]) * t,
  ];
}

ReaderTint resolveTint(ReaderTint tint, Brightness brightness) =>
    tint == ReaderTint.auto
    ? brightness == Brightness.dark
          ? ReaderTint.dark
          : ReaderTint.paper
    : tint;

/// A stretch of text on one page, and where it starts in that page's text.
typedef Pick = ({int page, String text, int? at});

/// Text the bar is about: a selection, or a highlight already there.
class _Target {
  _Target({
    required this.anchor,
    required this.below,
    required this.picks,
    this.highlightId,
    Object? bar,
  }) : bar = bar ?? Object();

  /// In the document.
  final Rect anchor;
  final bool below;
  final List<Pick> picks;
  final String? highlightId;

  /// Stands for the bar on the screen.
  final Object bar;

  /// This in place of [other], whose bar goes over to it.
  _Target after(_Target other) => _Target(
    anchor: anchor,
    below: below,
    picks: picks,
    highlightId: highlightId,
    bar: other.bar,
  );
}

/// The pages, with marks on them and what floats over them.
class ReaderView extends ConsumerStatefulWidget {
  const ReaderView({
    super.key,
    required this.paper,
    required this.source,
    required this.reader,
    required this.initialPage,
    this.initialSpot = 0,
    required this.onAsk,
    this.onTranslate,
    required this.onLookUp,
  });

  final Paper paper;
  final PdfDocumentRef source;
  final ReaderController reader;
  final int initialPage;

  /// See [Paper.lastSpot].
  final double initialSpot;

  /// Puts a question about a passage to the paper.
  final ValueChanged<String> onAsk;

  /// Translates a selected passage in the reader's AI translation tab.
  final void Function(String text, int? page)? onTranslate;

  /// Looks a passage up in the whole library.
  final ValueChanged<String> onLookUp;

  @override
  ConsumerState<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends ConsumerState<ReaderView> {
  late final LibraryNotifier _library = ref.read(libraryProvider.notifier);
  Timer? _saving;
  var _ready = false;

  /// The pages in view have been drawn once.
  var _drawn = false;
  var _atEnd = false;
  var _pressed = false;
  var _moved = false;
  double _share = 0;
  double _spot = 0;
  int? _page;
  Offset? _released;

  /// Whether a finger was the last to point at the pages.
  var _touched = false;

  /// Where the main button went down, null once that is no click anymore.
  Offset? _clicking;

  /// The pointer comes down for the second click of a double one.
  var _doubled = false;

  /// The word a finger rests on, and where it does. It picks on from there.
  PdfTextSelectionRange? _held;
  Offset _heldAt = Offset.zero;
  _Target? _target;

  /// [_target] and those before it that still fade.
  final _shown = <_Target>[];

  ReaderController get _reader => widget.reader;
  PdfViewerController get _viewer => widget.reader.viewer;

  @override
  void initState() {
    super.initState();
    _viewer.addListener(_handleMove);
    _viewer.visibleRenderState.addListener(_handleDrawn);
  }

  void _handleDrawn() {
    final state = _viewer.visibleRenderState.value;
    if (!_drawn &&
        (state == PdfVisibleRenderState.ready ||
            state == PdfVisibleRenderState.failed)) {
      _viewer.visibleRenderState.removeListener(_handleDrawn);
      setState(() => _drawn = true);
    }
  }

  @override
  void dispose() {
    _viewer
      ..removeListener(_handleMove)
      ..visibleRenderState.removeListener(_handleDrawn);
    if (_saving?.isActive ?? false) {
      _saving!.cancel();
      // The tree may be on its way out, which is no time for its listeners.
      scheduleMicrotask(_save);
    }
    super.dispose();
  }

  void _handleMove() {
    if (!_ready || !_viewer.isReady) {
      return;
    }
    final view = _viewer.visibleRect;
    final height = _viewer.documentSize.height;
    final share = height <= 0 ? 0.0 : (view.bottom / height).clamp(0.0, 1.0);
    final page = _viewer.pageNumber;
    final atEnd = view.bottom >= height - 24;
    if ((share - _share).abs() > 0.002 || page != _page) {
      _moved = _moved || _page != null;
      _share = share;
      _page = page;
      if (page != null) {
        final rect = _viewer.layout.pageLayouts[page - 1];
        _spot = ((view.top - rect.top) / rect.height).clamp(-1.0, 1.0);
      }
      _saving?.cancel();
      _saving = Timer(const Duration(milliseconds: 700), _save);
    }
    if (atEnd != _atEnd) {
      setState(() => _atEnd = atEnd);
    }
  }

  void _save() {
    final page = _page;
    if (page == null || !_moved) {
      return;
    }
    _library.editPaper(
      widget.paper.id,
      (own) => own.copyWith(
        lastPage: page,
        lastSpot: _spot,
        progress: math.max(own.progress, _share),
        reading: own.reading == ReadState.unread ? ReadState.reading : null,
      ),
    );
  }

  void _handleReady(PdfDocument document, PdfViewerController _) {
    _reader
      ..open(document)
      ..begin(widget.initialPage, widget.initialSpot);
    setState(() => _ready = true);
    _library.editPaper(
      widget.paper.id,
      (own) =>
          own.copyWith(openedAt: DateTime.now(), pages: document.pages.length),
    );
    unawaited(_reader.syncMarks(ref.read(highlightsProvider(widget.paper.id))));
  }

  /// The keys that move the page, softly where the viewer's own way would leap.
  bool? _handleKey(
    PdfViewerKeyHandlerParams _,
    LogicalKeyboardKey key,
    bool isPress,
  ) {
    final keys = HardwareKeyboard.instance;
    final main = keys.isControlPressed || keys.isMetaPressed;
    if (main &&
        (key == LogicalKeyboardKey.keyA || key == LogicalKeyboardKey.keyC)) {
      // Selecting and copying are the viewer's.
      return null;
    }
    if (keys.isAltPressed || !_viewer.isReady) {
      return false;
    }
    if (key == LogicalKeyboardKey.home ||
        keys.isMetaPressed && key == LogicalKeyboardKey.arrowUp) {
      unawaited(_reader.jump(page: 1));
      return true;
    }
    if (key == LogicalKeyboardKey.end ||
        keys.isMetaPressed && key == LogicalKeyboardKey.arrowDown) {
      _reader.goToEnd();
      return true;
    }
    if (main) {
      return false;
    }
    // A line of what was last read stays in view.
    final screen = _viewer.viewSize.height * 0.86;
    // Held down, the key comes some thirty times a second.
    final line = isPress ? 80.0 : 48.0;
    switch (key) {
      case LogicalKeyboardKey.arrowDown:
        _reader.scroll(Offset(0, line));
      case LogicalKeyboardKey.arrowUp:
        _reader.scroll(Offset(0, -line));
      case LogicalKeyboardKey.arrowRight when _reader.isWide:
        _reader.scroll(Offset(line, 0));
      case LogicalKeyboardKey.arrowLeft when _reader.isWide:
        _reader.scroll(Offset(-line, 0));
      // Held down, it would rush through the paper.
      case LogicalKeyboardKey.arrowRight when isPress:
        unawaited(_reader.turn(1));
      case LogicalKeyboardKey.arrowLeft when isPress:
        unawaited(_reader.turn(-1));
      case LogicalKeyboardKey.pageDown:
        _reader.scroll(Offset(0, screen));
      case LogicalKeyboardKey.pageUp:
        _reader.scroll(Offset(0, -screen));
      case LogicalKeyboardKey.space:
        _reader.scroll(Offset(0, keys.isShiftPressed ? -screen : screen));
      case LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowLeft:
        break;
      default:
        return null;
    }
    return true;
  }

  void _show(_Target? target) {
    if (target == null && _target == null) {
      return;
    }
    setState(() {
      final last = _target;
      if (target == null) {
        _target = null;
      } else if (last == null ||
          last.highlightId != null ||
          target.highlightId != null) {
        _target = target;
        _shown.add(target);
      } else {
        // The same selection, grown or shrunk.
        final next = target.after(last);
        _target = next;
        _shown[_shown.indexOf(last)] = next;
      }
    });
  }

  static String _plain(String text) => text
      .replaceAll(RegExp(r'[-\u00AD\uFFFE\u0002]\s*[\r\n]+\s*(?=[a-z])'), '')
      .replaceAll(RegExp(r'[\s\uFFFE\u0002]+'), ' ')
      .trim();

  Future<void> _showSelection() async {
    final selection = _viewer.textSelectionDelegate;
    if (!selection.hasSelectedText) {
      return;
    }
    final ranges = await selection.getSelectedTextRanges();
    if (!mounted || !_viewer.isReady) {
      return;
    }
    Rect? bounds;
    final picks = <Pick>[];
    for (final range in ranges) {
      final text = _plain(range.text);
      if (text.isEmpty) {
        continue;
      }
      picks.add((page: range.pageNumber, text: text, at: range.start));
      final rect = _viewer.calcRectForRectInsidePage(
        pageNumber: range.pageNumber,
        rect: range.bounds,
      );
      bounds = bounds?.expandToInclude(rect) ?? rect;
    }
    if (bounds == null) {
      return;
    }
    _show(
      _Target(anchor: bounds, below: _isBelow(bounds, _released), picks: picks),
    );
    if (ref.read(settingsProvider).autoTranslateSelection && picks.isNotEmpty) {
      final joined = picks.map((p) => p.text).join(' ');
      if (joined.trim().isNotEmpty) {
        ref
            .read(translationProvider.notifier)
            .translate(
              joined,
              paperId: widget.paper.id,
              paperTitle: widget.paper.title,
              page: picks.first.page,
            );
      }
    }
  }

  /// On the side of the text where the pointer let go, if there is room. A
  /// hand covers what is below it.
  bool _isBelow(Rect bounds, Offset? released) {
    final view = _viewer.visibleRect;
    final need =
        (_viewer.viewSize.width < 444 ? 122 : 74) / _viewer.currentZoom;
    if (bounds.top - need < view.top) {
      return true;
    }
    if (_touched || bounds.bottom + need > view.bottom) {
      return false;
    }
    return released != null &&
        _viewer.localToDocument(released).dy > bounds.center.dy;
  }

  void _handleSelection(PdfTextSelection selection) {
    if (!selection.hasSelectedText) {
      if (_target != null && _target!.highlightId == null) {
        _show(null);
      }
    } else if (!_pressed) {
      unawaited(_showSelection());
    }
  }

  bool _handleTap(
    BuildContext context,
    PdfViewerController controller,
    PdfViewerGeneralTapHandlerDetails details,
  ) {
    switch (details.type) {
      // A click has been dealt with when the button came up. The viewer tells
      // of it only after the time for a double click, which would feel slow.
      case PdfViewerGeneralTapType.tap:
        return true;
      case PdfViewerGeneralTapType.doubleTap:
        _doubled = true;
        _show(null);
        if (_touched) {
          _reader.toggleZoom(details.documentPosition);
        } else {
          unawaited(_pickWord(details.documentPosition, reach: 8));
        }
        return true;
      case PdfViewerGeneralTapType.longPress:
        _clicking = null;
        unawaited(_hold(details.documentPosition));
        return true;
      default:
        return false;
    }
  }

  /// The viewer's own way takes along what stands next to the word, and looking
  /// up “recall.” would miss most of the places with “recall”. And it wants the
  /// word hit exactly, which on a small page no finger does.
  Future<PdfTextSelectionRange?> _pickWord(
    Offset position, {
    required double reach,
  }) async {
    final word = await _reader.selection.wordNear(position, reach: reach);
    if (!mounted || word == null) {
      return null;
    }
    await _viewer.textSelectionDelegate.setTextSelectionPointRange(word);
    return word;
  }

  Future<void> _hold(Offset position) async {
    final word = await _pickWord(position, reach: 30);
    if (!mounted || word == null) {
      return;
    }
    unawaited(Feedback.forLongPress(context));
    if (_pressed) {
      _held = word;
      _heldAt = _viewer.documentToLocal(position);
    } else {
      unawaited(_showSelection());
    }
  }

  /// Picks on from the word held to where the finger is now.
  void _pickOn(PdfTextSelectionRange held, Offset position) {
    if ((position - _heldAt).distance < 14) {
      return;
    }
    // From here on the least move counts.
    _heldAt = Offset.infinite;
    final range = _reader.selection.wordsBetween(
      held,
      _viewer.localToDocument(position),
    );
    if (range != null) {
      unawaited(
        _viewer.textSelectionDelegate.setTextSelectionPointRange(range),
      );
      _reader.selection.grab(end: !(range.start < held.start));
    }
  }

  void _letGo() {
    _pressed = false;
    _held = null;
    _reader.selection.release();
  }

  void _point(PointerDeviceKind kind) {
    final touched = kind == PointerDeviceKind.touch;
    if (touched != _touched) {
      setState(() => _touched = touched);
      _reader.selection.byTouch = touched;
    }
  }

  void _handleClick(Offset position) {
    _reader.unpoint();
    final id = _reader.markAt(_viewer.localToDocument(position));
    final highlight = id == null
        ? null
        : ref
              .read(highlightsProvider(widget.paper.id))
              .where((entry) => entry.id == id)
              .firstOrNull;
    final bounds = id == null ? null : _reader.boundsOfMark(id);
    if (highlight == null || bounds == null) {
      if (_target?.highlightId != null) {
        _show(null);
      }
      unawaited(_viewer.textSelectionDelegate.clearTextSelection());
      return;
    }
    if (_target?.highlightId == id) {
      return;
    }
    unawaited(_viewer.textSelectionDelegate.clearTextSelection());
    _show(
      _Target(
        anchor: bounds,
        below: _isBelow(bounds, position),
        picks: [
          (page: highlight.page, text: highlight.quote, at: highlight.at),
        ],
        highlightId: id,
      ),
    );
  }

  /// Escape puts the bar away, from the page as well as from the bar.
  KeyEventResult _handleEscape(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        _target == null) {
      return KeyEventResult.ignored;
    }
    unawaited(_viewer.textSelectionDelegate.clearTextSelection());
    _show(null);
    return KeyEventResult.handled;
  }

  List<Highlight> _mark(_Target target, int color) {
    ref
        .read(settingsProvider.notifier)
        .change((state) => state.copyWith(highlightColor: color));
    final made = [
      for (final pick in target.picks)
        _library.addHighlight(
          paperId: widget.paper.id,
          page: pick.page,
          quote: pick.text,
          at: pick.at,
          color: color,
        ),
    ];
    unawaited(_viewer.textSelectionDelegate.clearTextSelection());
    _show(null);
    return made;
  }

  Future<void> _annotate(_Target target) async {
    final id =
        target.highlightId ??
        _mark(
          target,
          ref.read(settingsProvider).highlightColor,
        ).firstOrNull?.id;
    if (id == null) {
      return;
    }
    _show(null);
    final known = ref
        .read(highlightsProvider(widget.paper.id))
        .where((entry) => entry.id == id)
        .firstOrNull;
    final text = await askText(
      context,
      title: '批注',
      label: '写点什么',
      value: known?.note ?? '',
      kept: true,
      validator: (_) => null,
    );
    if (text != null) {
      _library.editHighlight(id, (own) => own.copyWith(note: text.trim()));
    }
  }

  Widget _bar(_Target target) {
    final id = target.highlightId;
    final mark = id == null
        ? null
        : ref.watch(
            highlightsProvider(widget.paper.id).select(
              (state) => state.where((entry) => entry.id == id).firstOrNull,
            ),
          );
    final text = target.picks.map((pick) => pick.text).join(' ');
    void leave() {
      unawaited(_viewer.textSelectionDelegate.clearTextSelection());
      _show(null);
    }

    return MarkBar(
      selected: mark?.color,
      onColor: (index) {
        if (id == null) {
          _mark(target, index);
        } else {
          _library.editHighlight(id, (own) => own.copyWith(color: index));
        }
      },
      actions: [
        MarkAction(PaperGlyphs.note, '写批注', () => unawaited(_annotate(target))),
        MarkAction(AppGlyphs.compose, '引用到笔记', () {
          final sources = [
            if (mark != null)
              MemoSource.highlight(mark, widget.paper)
            else
              for (final pick in target.picks)
                MemoSource.passage(
                  Passage(
                    paperId: widget.paper.id,
                    page: pick.page,
                    quote: pick.text,
                    at: pick.at,
                  ),
                  widget.paper,
                ),
          ];
          leave();
          unawaited(addToMemo(context, ref, sources));
        }),
        MarkAction(AppGlyphs.copy, '复制', () {
          unawaited(copyText(text));
          leave();
        }),
        MarkAction(PaperGlyphs.chat, '就这段提问', () {
          widget.onAsk(text);
          leave();
        }),
        if (widget.onTranslate != null)
          MarkAction(AppGlyphs.language, '翻译', () {
            widget.onTranslate!(text, target.picks.firstOrNull?.page);
            leave();
          }),
        MarkAction(AppGlyphs.search, '到知识库里查', () {
          leave();
          widget.onLookUp(text);
        }),
        if (id != null)
          MarkAction(AppGlyphs.delete, '删除划线', () {
            _show(null);
            if (mark != null) {
              removeHighlight(ref, mark);
            }
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final tint = resolveTint(
      ref.watch(settingsProvider.select((state) => state.readerTint)),
      colorScheme.brightness,
    );
    _reader.onDark = tint == ReaderTint.dark;
    ref.listen(
      highlightsProvider(widget.paper.id),
      (_, highlights) => unawaited(_reader.syncMarks(highlights)),
    );
    final matrix = switch (tint) {
      ReaderTint.dark => _darkTint,
      ReaderTint.sepia => _sepiaTint,
      _ => _paperTint,
    };
    final content = Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          onPointerHover: (event) => _point(event.kind),
          onPointerDown: (event) {
            _pressed = true;
            _point(event.kind);
            _clicking =
                event.buttons == kPrimaryButton &&
                    !_doubled &&
                    !_reader.selection.isOnDrop(event.localPosition)
                ? event.localPosition
                : null;
            _doubled = false;
            if (event.buttons != kSecondaryButton &&
                _target?.highlightId == null) {
              _show(null);
            }
          },
          onPointerMove: (event) {
            if (_clicking case final start?
                when (event.localPosition - start).distance >
                    computeHitSlop(event.kind, null)) {
              _clicking = null;
            }
            if (_held case final held?) {
              _pickOn(held, event.localPosition);
            }
          },
          onPointerUp: (event) {
            _letGo();
            _released = event.localPosition;
            final clicks = _clicking != null;
            _clicking = null;
            // Once the viewer has had the event as well.
            scheduleMicrotask(() {
              if (!mounted || !_ready || !_viewer.isReady) {
                return;
              }
              if (clicks) {
                _handleClick(event.localPosition);
              }
              if (_target == null) {
                unawaited(_showSelection());
              }
            });
          },
          onPointerCancel: (_) {
            _letGo();
            _clicking = null;
          },
          child: TweenAnimationBuilder<List<double>>(
            tween: _TintTween(end: matrix),
            duration: context.motionDuration(const Duration(milliseconds: 420)),
            curve: Easing.standard,
            // The viewer's own selection stays unseen under the reader's.
            builder: (context, matrix, _) => DefaultSelectionStyle(
              selectionColor: Colors.transparent,
              child: PdfViewer(
                widget.source,
                controller: _viewer,
                initialPageNumber: widget.initialPage,
                params: _paramsFor(context, matrix, colorScheme),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: SpringFade(
              visible: !_drawn,
              spring: const SpringSpec(150, 1),
              child: _drawn ? null : _Opening(tint: matrix),
            ),
          ),
        ),
        const Positioned(top: 0, left: 0, right: 0, child: _TopEdge()),
        if (_ready) ...[
          Positioned.fill(child: SelectionDrops(selection: _reader.selection)),
          Positioned.fill(child: _Thumb(viewer: _viewer)),
          // One bar for each target: going from one mark to another, the
          // first fades where it is while the next comes up at its own.
          for (final target in _shown)
            _Glide(
              key: ObjectKey(target.bar),
              viewer: _viewer,
              anchor: target.anchor,
              below: target.below,
              fringe: _touched && target.highlightId == null ? 22 : 0,
              child: SpringFade(
                visible: target == _target,
                scale: 0.86,
                spring: Springs.lively,
                entersAtFirst: true,
                onGone: () => setState(() => _shown.remove(target)),
                child: target == _target ? _bar(target) : null,
              ),
            ),
        ],
        Positioned(
          left: 0,
          right: 0,
          bottom: MediaQuery.paddingOf(context).bottom + 16,
          child: Rise(
            visible: _ready,
            child: !_ready
                ? null
                : _Foot(
                    reader: _reader,
                    paperId: widget.paper.id,
                    ended:
                        _atEnd &&
                        _moved &&
                        widget.paper.reading != ReadState.read,
                    onFinish: () => _library.editPaper(
                      widget.paper.id,
                      (own) =>
                          own.copyWith(reading: ReadState.read, progress: 1),
                    ),
                  ),
          ),
        ),
      ],
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleEscape,
      // For the Edit menu of a Mac.
      child: Actions(
        actions: {
          CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
            onInvoke: (_) => _viewer.textSelectionDelegate.copyTextSelection(),
          ),
          SelectAllTextIntent: CallbackAction<SelectAllTextIntent>(
            onInvoke: (_) => _viewer.textSelectionDelegate.selectAllText(),
          ),
        },
        child: ClipRect(child: content),
      ),
    );
  }

  PdfViewerParams _paramsFor(
    BuildContext context,
    List<double> matrix,
    ColorScheme colorScheme,
  ) => PdfViewerParams(
    backgroundColor: Colors.transparent,
    sizeDelegateProvider: const ReaderSizing(),
    interactionDelegateProvider:
        const PdfViewerScrollInteractionDelegateProviderPhysics(),
    scrollByMouseWheel: 0.9,
    // Pages are drawn well before they come into view.
    verticalCacheExtent: 2.5,
    pageImageColorFilter: ColorFilter.matrix(matrix),
    pageDropShadow: const BoxShadow(
      color: Color(0x24000000),
      blurRadius: 18,
      offset: Offset(0, 3),
    ),
    textSelectionParams: PdfTextSelectionParams(
      enableSelectionHandles: _touched ? true : null,
      onTextSelectionChange: _handleSelection,
      buildSelectionHandle: _buildGrip,
      calcSelectionHandleOffset: _reader.selection.gripOffset,
      onSelectionHandlePanStart: (anchor) => _reader.selection.grab(
        end: anchor.type == PdfTextSelectionAnchorType.b,
      ),
      onSelectionHandlePanEnd: (_) => _reader.selection.release(),
      magnifier: PdfViewerSelectionMagnifierParams(
        enabled: true,
        animationDuration: Duration.zero,
        shouldShowMagnifier: _showsLens,
        shouldShowMagnifierForAnchor: (_, _, _) => true,
        getMagnifierRectForAnchor: (_, _, _) => _reader.selection.lensView,
        calcPosition: _placeLens,
        builder: _buildLens,
      ),
    ),
    buildContextMenu: (_, _) => null,
    keyHandlerParams: const PdfViewerKeyHandlerParams(autofocus: true),
    onKey: _handleKey,
    onGeneralTap: _handleTap,
    onViewerReady: _handleReady,
    linkHandlerParams: PdfLinkHandlerParams(
      linkColor: colorScheme.primary.withValues(alpha: 0.08),
      onLinkTap: (link) {
        if (link.dest case final dest?) {
          unawaited(_reader.goToDest(dest));
        }
      },
    ),
    loadingBannerBuilder: (_, _, _) => const SizedBox.shrink(),
    errorBannerBuilder: (context, error, _, _) => EmptyState(
      glyph: AppGlyphs.warning,
      title: '打不开这个 PDF',
      detail: '$error',
      isError: true,
    ),
    pagePaintCallbacks: [
      _reader.paintFinds,
      _reader.paintMarks,
      _reader.paintSelection,
    ],
  );

  /// What a finger pulls at. What it sees there is [SelectionDrops].
  static Widget _buildGrip(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerTextSelectionAnchorHandleState state,
  ) => const ColoredBox(
    color: Colors.transparent,
    child: SizedBox.square(dimension: ReaderSelection.grip),
  );

  bool _showsLens() => _touched && _reader.selection.lens > 0;

  Offset? _placeLens(
    Size? size,
    Rect anchor,
    Rect? handle,
    PdfTextSelectionAnchor end,
    Offset pointer, {
    double margin = 0,
    double? marginOnTop,
    double? marginOnBottom,
  }) => _reader.selection.lensPlace;

  Widget _buildLens(
    BuildContext context,
    PdfTextSelectionAnchor end,
    PdfViewerSelectionMagnifierParams params,
    Widget content,
    Size size,
    Offset pointer,
    Offset place,
  ) => _Lens(selection: _reader.selection, child: content);
}

/// What stands around the end of the selection a finger pulls at, larger.
class _Lens extends StatelessWidget {
  const _Lens({required this.selection, required this.child});

  final ReaderSelection selection;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Opacity(
      opacity: selection.lens,
      child: Transform.scale(
        scale: selection.lensScale,
        alignment: Alignment.bottomCenter,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            shape: ReaderSelection.lensShape,
            shadows: const [
              BoxShadow(
                color: Color(0x38000000),
                blurRadius: 18,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: ClipPath(
            clipper: ShapeBorderClipper(shape: ReaderSelection.lensShape),
            child: SizedBox.fromSize(
              size: ReaderSelection.lensSize,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Keeps the bar at its place in the document, and takes it along when what it
/// is about changes.
class _Glide extends StatelessWidget {
  const _Glide({
    super.key,
    required this.viewer,
    required this.anchor,
    required this.below,
    required this.fringe,
    required this.child,
  });

  final PdfViewerController viewer;

  /// In the document.
  final Rect anchor;
  final bool below;

  /// See [MarkBarLayout.fringe].
  final double fringe;
  final Widget child;

  @override
  Widget build(BuildContext context) => SpringBuilder(
    value: anchor.center.dx,
    builder: (context, x, child) => SpringBuilder(
      value: below ? anchor.bottom : anchor.top,
      builder: (context, y, child) => SpringBuilder(
        value: below ? 1 : 0,
        builder: (context, below, child) => ListenableBuilder(
          listenable: viewer,
          builder: (context, child) => !viewer.isReady
              ? const SizedBox.shrink()
              : CustomSingleChildLayout(
                  delegate: MarkBarLayout(
                    anchor: MatrixUtils.transformPoint(
                      viewer.value,
                      Offset(x, y),
                    ),
                    below: below,
                    fringe: fringe,
                  ),
                  child: child,
                ),
          child: child,
        ),
        child: child,
      ),
      child: child,
    ),
    child: child,
  );
}

/// Pages run out softly under the bar instead of being cut there.
class _TopEdge extends StatelessWidget {
  const _TopEdge();

  @override
  Widget build(BuildContext context) {
    final color = SurfaceLevel.page.colorOf(context.colorScheme);
    return IgnorePointer(
      child: SizedBox(
        height: 14,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [color, color.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );
  }
}

/// A sheet where the page is about to be.
class _Opening extends StatelessWidget {
  const _Opening({required this.tint});

  final List<double> tint;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: FractionallySizedBox(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: readerPageWidth),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: ColorFiltered(
            colorFilter: ColorFilter.matrix(tint),
            child: const ColoredBox(color: Color(0xFFFFFFFF)),
          ),
        ),
      ),
    ),
  );
}

/// Where the view stands in the document; shows while it moves or is pointed
/// at, and can be dragged.
class _Thumb extends StatefulWidget {
  const _Thumb({required this.viewer});

  final PdfViewerController viewer;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  Timer? _idle;
  var _awake = false;
  var _hovered = false;
  var _dragging = false;
  double _top = 0;

  @override
  void initState() {
    super.initState();
    widget.viewer.addListener(_handleMove);
  }

  @override
  void dispose() {
    widget.viewer.removeListener(_handleMove);
    _idle?.cancel();
    super.dispose();
  }

  void _handleMove() {
    if (!widget.viewer.isReady) {
      return;
    }
    final top = widget.viewer.visibleRect.top;
    if ((top - _top).abs() < 0.5) {
      return;
    }
    _top = top;
    _idle?.cancel();
    _idle = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) {
        setState(() => _awake = false);
      }
    });
    if (!_awake) {
      setState(() => _awake = true);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ListenableBuilder(
      listenable: widget.viewer,
      builder: (context, _) {
        final viewer = widget.viewer;
        if (!viewer.isReady) {
          return const SizedBox.shrink();
        }
        final view = viewer.visibleRect;
        final whole = viewer.documentSize.height;
        final range = whole - view.height;
        if (range <= 1) {
          return const SizedBox.shrink();
        }
        final track = constraints.maxHeight - 16;
        final length = math.max(44.0, track * view.height / whole);
        final share = (view.top / range).clamp(0.0, 1.0);
        final shown = _awake || _hovered || _dragging;
        return Stack(
          children: [
            Positioned(
              right: 2,
              top: 8 + (track - length) * share,
              width: 14,
              height: length,
              child: MouseRegion(
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: GestureDetector(
                  onVerticalDragStart: (_) => setState(() => _dragging = true),
                  onVerticalDragEnd: (_) => setState(() => _dragging = false),
                  onVerticalDragCancel: () => setState(() => _dragging = false),
                  onVerticalDragUpdate: (details) {
                    final step =
                        details.delta.dy /
                        math.max(1, track - length) *
                        range *
                        viewer.currentZoom;
                    viewer.value = viewer.calcMatrixForClampedToNearestBoundary(
                      viewer.value.clone()
                        ..leftTranslateByDouble(0, -step, 0, 1),
                      viewSize: viewer.viewSize,
                    );
                  },
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: AnimatedOpacity(
                      duration: context.motionDuration(commonDuration),
                      opacity: shown ? 1 : 0,
                      child: AnimatedContainer(
                        duration: context.motionDuration(midDuration),
                        width: _hovered || _dragging ? 9 : 5,
                        decoration: ShapeDecoration(
                          color: context.colorScheme.onSurfaceVariant
                              .withValues(alpha: 0.55),
                          shape: AppShape.full,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// Page and zoom, the finds of a search, and the offer to call it read.
class _Foot extends StatelessWidget {
  const _Foot({
    required this.reader,
    required this.paperId,
    required this.ended,
    required this.onFinish,
  });

  final ReaderController reader;
  final String paperId;
  final bool ended;
  final VoidCallback onFinish;

  Future<void> _askPage(BuildContext context) async {
    final viewer = reader.viewer;
    final count = viewer.pageCount;
    final text = await askText(
      context,
      title: '跳到某一页',
      label: '1 – $count',
      value: '${viewer.pageNumber ?? 1}',
      validator: (value) {
        final page = int.tryParse(value?.trim() ?? '');
        return page == null || page < 1 || page > count
            ? '请填 1 到 $count 之间的页码'
            : null;
      },
    );
    if (text != null) {
      unawaited(reader.jump(page: int.parse(text.trim())));
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewer = reader.viewer;
    final style = AppTextStyle.footnote.of(context, emphasized: true).toTabular;
    Widget button(Glyph glyph, String tooltip, VoidCallback? onPressed) =>
        Tooltip(
          message: tooltip,
          child: PressSurface(
            fill: Colors.transparent,
            shape: AppShape.circle,
            onPressed: onPressed,
            child: SizedBox.square(
              dimension: 34,
              child: Center(
                child: GlyphIcon(
                  glyph,
                  size: 18,
                  color: onPressed == null
                      ? context.colorScheme.onSurface.opacity30
                      : context.colorScheme.onSurface,
                ),
              ),
            ),
          ),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        StackedRise(
          visible: ended,
          child: !ended
              ? null
              : Plate(
                  padding: const EdgeInsets.fromLTRB(18, 6, 8, 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 10,
                    children: [
                      Text('读到末尾了', style: style),
                      TonalButton(
                        size: TonalButtonSize.compact,
                        label: '标为已读',
                        onPressed: onFinish,
                      ),
                    ],
                  ),
                ),
        ),
        ListenableBuilder(
          listenable: reader,
          builder: (context, _) => StackedRise(
            visible: reader.canGoBack,
            child: Plate(
              padding: const EdgeInsets.all(5),
              child: PressSurface(
                fill: Colors.transparent,
                shape: AppShape.full,
                onPressed: () => unawaited(reader.goBack()),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 14, 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 7,
                    children: [
                      const GlyphIcon(AppGlyphs.undo, size: 16),
                      Text('回到刚才的位置', style: style),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        ListenableBuilder(
          listenable: reader,
          builder: (context, _) {
            final searcher = reader.searcher;
            final count = searcher.matches.length;
            final searching = (searcher.pattern?.toString() ?? '').isNotEmpty;
            return StackedRise(
              visible: searching,
              child: !searching
                  ? null
                  // Part of the field above, which stays in use meanwhile.
                  : TextFieldTapRegion(
                      child: Plate(
                        padding: const EdgeInsets.fromLTRB(18, 5, 6, 5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            SpringSize(
                              axis: Axis.horizontal,
                              child: RollingText(
                                count == 0
                                    ? searcher.isSearching
                                          ? '正在找…'
                                          : '没有找到'
                                    : '第 ${(searcher.currentIndex ?? 0) + 1} / $count 处',
                                style: style,
                              ),
                            ),
                            button(
                              AppGlyphs.chevronUp,
                              '上一处',
                              count == 0
                                  ? null
                                  : () => unawaited(searcher.goToPrevMatch()),
                            ),
                            button(
                              AppGlyphs.chevronDown,
                              '下一处',
                              count == 0
                                  ? null
                                  : () => unawaited(searcher.goToNextMatch()),
                            ),
                          ],
                        ),
                      ),
                    ),
            );
          },
        ),
        Plate(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: ListenableBuilder(
            listenable: viewer,
            builder: (context, _) {
              if (!viewer.isReady) {
                return const SizedBox(height: 34, width: 200);
              }
              final page = viewer.pageNumber ?? 1;
              final zoom = viewer.currentZoom;
              return FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PageBookmarkButton(paperId: paperId, page: page),
                    button(
                      AppGlyphs.chevronUp,
                      '上一页',
                      page <= 1 ? null : () => unawaited(reader.turn(-1)),
                    ),
                    Tooltip(
                      message: '跳到某一页',
                      child: PressSurface(
                        fill: Colors.transparent,
                        shape: AppShape.full,
                        onPressed: () => unawaited(_askPage(context)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              RollingNumber('$page', style: style),
                              Text(' / ${viewer.pageCount}', style: style),
                            ],
                          ),
                        ),
                      ),
                    ),
                    button(
                      AppGlyphs.chevronDown,
                      '下一页',
                      page >= viewer.pageCount
                          ? null
                          : () => unawaited(reader.turn(1)),
                    ),
                    Container(
                      width: 1,
                      height: 16,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      color: context.colorScheme.outlineVariant,
                    ),
                    button(
                      PaperGlyphs.zoomOut,
                      '缩小',
                      zoom <= viewer.minScale * 1.01
                          ? null
                          : () => reader.zoomBy(1 / 1.2),
                    ),
                    SizedBox(
                      width: 46 * MediaQuery.textScalerOf(context).scale(1),
                      child: Text(
                        '${(zoom * 72 / 96 * 100).round()}%',
                        textAlign: TextAlign.center,
                        style: style,
                      ),
                    ),
                    button(
                      PaperGlyphs.zoomIn,
                      '放大',
                      zoom >= viewer.maxScale * 0.99
                          ? null
                          : () => reader.zoomBy(1.2),
                    ),
                    button(
                      PaperGlyphs.fitWidth,
                      '适合宽度',
                      () => unawaited(reader.fitWidth()),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class PageBookmarkButton extends ConsumerWidget {
  const PageBookmarkButton({
    super.key,
    required this.paperId,
    required this.page,
  });
  final String paperId;
  final int page;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mark = ref.watch(
      highlightsProvider(paperId).select(
        (marks) =>
            marks.where((m) => m.isBookmark && m.page == page).firstOrNull,
      ),
    );
    final scheme = context.colorScheme;
    return Tooltip(
      message: mark == null ? '标记当前页' : '移除本页书签',
      child: PressSurface(
        onPressed: () {
          if (mark != null) {
            removeHighlight(ref, mark);
          } else {
            ref.read(libraryProvider.notifier).bookmark(paperId, page);
            showMessage('已标记第 $page 页，可在「笔记 → 批注」里回读');
          }
        },
        fill: Colors.transparent,
        shape: AppShape.circle,
        child: SizedBox.square(
          dimension: 34,
          child: SpringBuilder(
            value: mark == null ? 0 : 1,
            spring: Springs.lively,
            builder: (context, t, _) => Center(
              child: GlyphIcon(
                PaperGlyphs.bookmark,
                size: 18 + 2 * t,
                fill: t.clamp(0, 1),
                color: Color.lerp(
                  scheme.onSurface,
                  scheme.primary,
                  t.clamp(0, 1),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
