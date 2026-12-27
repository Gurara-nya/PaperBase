import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/widgets.dart';

import '../ui/ui.dart';
import 'plate.dart';

/// Follows actual layout changes, not individual tokens. Only the outer,
/// vertical scroll view participates: panning a table or equation is local.
class AnswerTimeline extends StatefulWidget {
  const AnswerTimeline({
    super.key,
    required this.controller,
    required this.active,
    required this.child,
    this.maxContentWidth = double.infinity,
    this.contentMargin = 16,
    this.contentStart,
  });

  final ScrollController controller;
  final bool active;
  final Widget child;
  final double maxContentWidth;
  final double contentMargin;
  final double? contentStart;

  /// A text-selection gesture must not have its content scrolled away.
  static void pause(BuildContext context) =>
      context.findAncestorStateOfType<_AnswerTimelineState>()?._pause();

  @override
  State<AnswerTimeline> createState() => _AnswerTimelineState();
}

class _AnswerTimelineState extends State<AnswerTimeline> {
  static const _endTolerance = 1.0;
  final _showButton = ValueNotifier(false);
  bool _follow = true;
  bool _scheduled = false;
  bool _moving = false;
  bool _userScrolling = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(AnswerTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        widget.controller != oldWidget.controller) {
      _generation++;
      _moving = false;
      _userScrolling = false;
      _follow = true;
      _schedule();
    }
  }

  @override
  void dispose() {
    _generation++;
    _showButton.dispose();
    super.dispose();
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final scroll = widget.controller;
      if (!widget.active ||
          scroll.positions.length != 1 ||
          !scroll.position.hasContentDimensions) {
        _showButton.value = false;
        return;
      }
      final position = scroll.position;
      final away = position.extentAfter > _endTolerance;
      _showButton.value = away && !_follow;
      if (away && _follow && !_moving && !_userScrolling) {
        _moveToEnd(position);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pause() {
    if (!widget.active) return;
    final wasMoving = _moving;
    _generation++;
    _follow = false;
    _moving = false;
    if (wasMoving && widget.controller.positions.length == 1) {
      final p = widget.controller.position;
      if (p.isScrollingNotifier.value) p.jumpTo(p.pixels);
    }
    _schedule();
  }

  void _resume() {
    _follow = true;
    _userScrolling = false;
    _schedule();
  }

  void _moveToEnd(ScrollPosition p) {
    final distance = p.extentAfter;
    if (context.disableAnimations) {
      p.jumpTo(p.maxScrollExtent);
      return;
    }
    _moving = true;
    final generation = ++_generation;
    final ms = (95 + distance * 0.17).round().clamp(110, 340);
    unawaited(
      p
          .animateTo(
            p.maxScrollExtent,
            duration: Duration(milliseconds: ms),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (!mounted || generation != _generation) return;
            _moving = false;
            _schedule();
          }),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (!widget.active ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    final atEnd = notification.metrics.extentAfter <= _endTolerance;
    if (notification is ScrollStartNotification &&
            notification.dragDetails != null ||
        notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle) {
      _generation++;
      _moving = false;
      _userScrolling = true;
    }
    if (notification is ScrollUpdateNotification &&
        (!_moving || notification.dragDetails != null)) {
      // Includes keyboard, scrollbar, wheel, touch and inertial scrolling.
      if (_userScrolling ||
          notification.dragDetails != null ||
          (notification.scrollDelta ?? 0) < 0 ||
          atEnd) {
        _follow = atEnd;
        _schedule();
      }
    }
    if (notification is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      _follow = atEnd;
      _schedule();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final endInset = math.max(
          widget.contentMargin,
          box.maxWidth -
              widget.maxContentWidth -
              (widget.contentStart ?? widget.contentMargin),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (event) {
                if (event.depth == 0 && event.metrics.axis == Axis.vertical) {
                  _schedule();
                }
                return false;
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent &&
                        event.scrollDelta.dy < 0 &&
                        event.scrollDelta.dx == 0) {
                      _pause();
                    }
                  },
                  child: widget.child,
                ),
              ),
            ),
            PositionedDirectional(
              end: endInset,
              bottom: 12,
              child: ValueListenableBuilder<bool>(
                valueListenable: _showButton,
                builder: (context, show, _) => Rise(
                  visible: show,
                  child: show
                      ? Plate(
                          radius: null,
                          padding: EdgeInsets.zero,
                          child: IconButton(
                            tooltip: '滚动到底部',
                            style: const ButtonStyle(
                              minimumSize: Size.square(46),
                            ),
                            onPressed: _resume,
                            icon: GlyphIcon(
                              AppGlyphs.arrowDown,
                              size: 20,
                              color: context.colorScheme.primary,
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Source excerpts are available on demand without pushing a long answer
/// several screens above the latest reply.
class AnswerDetails extends StatefulWidget {
  const AnswerDetails({super.key, required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  State<AnswerDetails> createState() => _AnswerDetailsState();
}

class _AnswerDetailsState extends State<AnswerDetails> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        PressSurface(
          onPressed: () {
            if (!_expanded) AnswerTimeline.pause(context);
            setState(() => _expanded = !_expanded);
          },
          fill: Colors.transparent,
          shape: AppShape.all(ReadingLayout.insetRadius),
          childFills: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Row(
              spacing: 8,
              children: [
                GlyphIcon(PaperGlyphs.quote, size: 16, color: scheme.primary),
                Expanded(
                  child: SwapText(
                    widget.label,
                    style: AppTextStyle.footnote
                        .of(context, emphasized: true)
                        .copyWith(color: scheme.primary),
                  ),
                ),
                SpringBuilder(
                  value: _expanded ? 1 : 0,
                  spring: Springs.size,
                  builder: (context, v, child) =>
                      Transform.rotate(angle: 3.14159265359 * v, child: child),
                  child: GlyphIcon(
                    AppGlyphs.chevronDown,
                    color: scheme.onSurfaceVariant,
                    size: 15,
                  ),
                ),
              ],
            ),
          ),
        ),
        SpringReveal(visible: _expanded, child: widget.child),
      ],
    );
  }
}
