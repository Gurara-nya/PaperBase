import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

/// A page with a pane at its end side. The pane opens, closes and is dragged
/// by one spring value, so the page beside it always follows. The one that
/// stands at the window's edge keeps clear of a system's bar there.
class SplitPane extends StatefulWidget {
  const SplitPane({
    super.key,
    required this.open,
    required this.page,
    required this.pane,
    this.width = 400,
    this.minWidth = 320,
    this.maxShare = 0.6,
    this.gap = 0,
    this.onSystemBack,
  });

  final bool open;
  final Widget page;

  /// Kept until the pane has closed; null leaves the last one.
  final Widget? pane;
  final double width;
  final double minWidth;
  final double maxShare;
  final double gap;
  final VoidCallback? onSystemBack;

  @override
  State<SplitPane> createState() => _SplitPaneState();
}

class _SplitPaneState extends State<SplitPane> {
  late double _width = widget.width;
  late Widget? _pane = widget.pane;
  late bool _present = widget.open;
  bool _grip = false;

  @override
  void didUpdateWidget(SplitPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pane = widget.pane ?? _pane;
    _present = _present || widget.open;
  }

  /// What the page still has to keep clear of itself.
  static MediaQueryData _besidePane(MediaQueryData data, double share) {
    final left = data.padding.right * (1 - share.clamp(0.0, 1.0));
    return data.copyWith(
      padding: data.padding.copyWith(right: left),
      viewPadding: data.viewPadding.copyWith(
        right: math.max(0, data.viewPadding.right - data.padding.right) + left,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final system = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final onBack = widget.onSystemBack;
    return PopGuard(
      onPop:
          defaultTargetPlatform == TargetPlatform.android &&
              widget.open &&
              onBack != null
          ? (_) {
              FocusScope.of(context).unfocus();
              onBack();
              return false;
            }
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final most = math.max(
            widget.minWidth,
            constraints.maxWidth * widget.maxShare,
          );
          final width = _width.clamp(widget.minWidth, most).toDouble();
          return SpringBuilder(
            value: widget.open ? 1 : 0,
            spring: Springs.page,
            onRest: () {
              if (!widget.open && _present) {
                setState(() => _present = false);
              }
            },
            builder: (context, share, page) {
              final shown =
                  math.max(0.0, share) * (width + widget.gap + system.right);
              return Stack(
                children: [
                  // Beside the page too, nothing under this one shows through.
                  Positioned.fill(
                    child: ColoredBox(
                      color: SurfaceLevel.page.colorOf(colorScheme),
                    ),
                  ),
                  Positioned.fill(
                    right: shown,
                    child: Roomy(
                      least: math.min(constraints.maxWidth, 340),
                      child: MediaQuery(
                        data: _besidePane(MediaQuery.of(context), share),
                        child: page!,
                      ),
                    ),
                  ),
                  if (_present && _pane != null)
                    Positioned(
                      top: system.top,
                      // Unlike the main page, this pane is a sibling of the
                      // scaffold. Consume the live IME inset exactly once.
                      bottom: keyboard,
                      left: constraints.maxWidth - shown + widget.gap,
                      width: width,
                      child: MediaQuery(
                        data: MediaQuery.of(context)
                            .removeViewInsets(removeBottom: true)
                            .removePadding(
                              removeLeft: true,
                              removeTop: true,
                              removeRight: true,
                            ),
                        child: Fade(
                          opacity: share.clamp(0.0, 1.0),
                          // One of another kind fades in over the one before,
                          // which goes once it is covered: their frames are one.
                          child: AnimatedSwitcher(
                            duration: context.motionDuration(commonDuration),
                            switchInCurve: const Interval(
                              0,
                              0.7,
                              curve: Curves.easeOut,
                            ),
                            switchOutCurve: const Interval(0, 0.3),
                            layoutBuilder: (current, previous) => Stack(
                              fit: StackFit.expand,
                              children: [...previous, ?current],
                            ),
                            child: KeyedSubtree(
                              key: ValueKey(_pane.runtimeType),
                              child: FootShade(child: _pane!),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_present)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: constraints.maxWidth - shown + widget.gap - 5,
                      width: 10,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeLeftRight,
                        onEnter: (_) => setState(() => _grip = true),
                        onExit: (_) => setState(() => _grip = false),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onHorizontalDragUpdate: (details) => setState(
                            () => _width = (width - details.delta.dx).clamp(
                              widget.minWidth,
                              most,
                            ),
                          ),
                          child: Center(
                            child: AnimatedContainer(
                              duration: context.motionDuration(midDuration),
                              width: 3,
                              height: _grip ? 56 : 28,
                              decoration: ShapeDecoration(
                                color: colorScheme.onSurfaceVariant.withValues(
                                  alpha: _grip ? 0.5 : 0,
                                ),
                                shape: AppShape.full,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
            child: widget.page,
          );
        },
      ),
    );
  }
}

/// What stands in a [SplitPane]: a bar with a way to close it, over content
/// that changes places when [contentKey] does.
class PaneFrame extends StatelessWidget {
  const PaneFrame({
    super.key,
    required this.contentKey,
    required this.onClose,
    this.actions = const [],
    this.foot,
    required this.child,
  });

  final Object contentKey;
  final VoidCallback onClose;
  final List<Widget> actions;

  /// Stays below the content while that scrolls.
  final Widget? foot;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 12, 12),
    child: DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.block.colorOf(context.colorScheme),
        shape: AppShape.all(28),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(28),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '收起',
                    onPressed: onClose,
                    icon: const GlyphIcon(AppGlyphs.close, size: 20),
                  ),
                  const Spacer(),
                  ...actions,
                ],
              ),
            ),
            Expanded(
              child: SpringSwap(
                resizes: false,
                lift: 12,
                child: PageScroll(
                  key: ValueKey(contentKey),
                  padding: EdgeInsets.fromLTRB(
                    18,
                    4,
                    18,
                    (foot == null ? context.bottomInset : 0) + 24,
                  ),
                  child: child,
                ),
              ),
            ),
            ?foot,
          ],
        ),
      ),
    ),
  );
}
