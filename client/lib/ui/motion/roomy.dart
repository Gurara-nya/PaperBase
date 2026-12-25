import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Keeps a page at a width it was made for while what stands beside it is
/// still on its way out of a window that got narrow at once: the page's end is
/// uncovered then, rather than the page being squeezed.
class Roomy extends StatelessWidget {
  const Roomy({super.key, required this.least, required this.child});

  final double least;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(constraints.maxWidth, least);
        return OverflowBox(
          alignment: AlignmentDirectional.topStart,
          minWidth: width,
          maxWidth: width,
          child: child,
        );
      },
    ),
  );
}
