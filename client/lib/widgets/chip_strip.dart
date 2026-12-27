import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../ui/ui.dart';
import 'plate.dart';

/// Chips to narrow a page down with, as one row on a plate under the app bar.
class ChipStrip extends StatelessWidget {
  const ChipStrip({super.key, this.leading, required this.children});

  /// An active filter can be cleared even after scrolling to a far collection.
  final Widget? leading;
  final List<Widget> children;

  static const height = ReadingLayout.gap + ReadingLayout.stripHeight;
  static const _edge = ReadingLayout.controlInset;

  /// The room a chip has from top to bottom.
  static const inner = ReadingLayout.stripHeight - 2 * _edge;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsetsDirectional.only(
      top: ReadingLayout.gap,
      start: ReadingLayout.pageStart(context),
      end: context.listInsets.margin,
    ),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Plate(
        // The plate and its inset scroll clip share concentric end caps.
        radius: null,
        padding: const EdgeInsets.all(_edge),
        child: Row(
          mainAxisSize: MainAxisSize.max,
          children: [
            ?leading,
            Flexible(
              child: _SideScroll(child: Row(spacing: 4, children: children)),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Sets two kinds of chips in a [ChipStrip] apart.
class ChipStripDivider extends StatelessWidget {
  const ChipStripDivider({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 18,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: context.colorScheme.outlineVariant,
  );
}

/// A row that may be wider than its room. The wheel of a mouse, which only
/// goes up and down, moves it sideways.
class _SideScroll extends StatefulWidget {
  const _SideScroll({required this.child});

  final Widget child;

  @override
  State<_SideScroll> createState() => _SideScrollState();
}

class _SideScrollState extends State<_SideScroll> {
  final _controller = ScrollController();

  void _handleSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dx != 0) {
      return;
    }
    final position = _controller.position;
    final delta = event.scrollDelta.dy;
    final room = delta < 0 ? position.extentBefore : position.extentAfter;
    if (room > 0) {
      GestureBinding.instance.pointerSignalResolver.register(
        event,
        (_) => position.pointerScroll(delta),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Fades the ends out as far as something is left to scroll to there. It is
  /// asked as the row is painted, when the row's length is known.
  Shader _ends(Rect bounds) {
    final position = _controller.hasClients ? _controller.position : null;
    final known = position != null && position.hasContentDimensions;
    double share(double left, double reach) =>
        left.clamp(0.0, reach) / bounds.width;
    final start = known ? share(position.extentBefore, 22) : 0.0;
    final end = known ? share(position.extentAfter, 30) : 0.0;
    return LinearGradient(
      colors: const [
        Colors.transparent,
        Colors.black,
        Colors.black,
        Colors.transparent,
      ],
      stops: [0, start, 1 - end, 1],
    ).createShader(bounds);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: _handleSignal,
    child: ClipRRect(
      borderRadius: AppRadius.full,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: _ends,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}
