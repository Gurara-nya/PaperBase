import 'package:flutter/widgets.dart';

/// Scrolls a page that is one piece, as [SingleChildScrollView] does. That one
/// puts itself back in range the moment the page gets shorter than where it
/// stands; this one leaves the way back to the physics, which glide.
class PageScroll extends StatelessWidget {
  const PageScroll({
    super.key,
    this.controller,
    required this.padding,
    required this.child,
  });

  final ScrollController? controller;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    controller: controller,
    slivers: [
      SliverPadding(
        padding: padding,
        sliver: SliverToBoxAdapter(child: child),
      ),
    ],
  );
}
