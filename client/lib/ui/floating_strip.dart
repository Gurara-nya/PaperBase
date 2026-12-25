import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// Floats [strip] over the top of [body], right below the page's bar. What the
/// body shows runs on under both; a list in it starts clear of them by its
/// `contentTopPadding`.
class FloatingStrip extends StatelessWidget {
  const FloatingStrip({
    super.key,
    required this.height,
    required this.strip,
    required this.body,
  });

  final double height;
  final Widget strip;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final bar = context.appBarInset;
    final inset = bar + height;
    final media = MediaQuery.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        MediaQuery(
          data: media.copyWith(padding: media.padding.copyWith(top: inset)),
          child: TopInsetScope(
            inset: inset,
            child: FloatingBarScope(
              inset: inset,
              child: RepaintBoundary(child: body),
            ),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: RepaintBoundary(
            child: FloatingHeader(
              backgroundColor: SurfaceLevel.page.colorOf(context.colorScheme),
              fadeStart: (bar - 28) / inset,
              overhang: 16,
              lean: LiquidGlassScope.of(context) ? pageScrimLean : 0,
              child: Padding(
                padding: EdgeInsets.only(top: bar),
                child: SizedBox(height: height, child: strip),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
