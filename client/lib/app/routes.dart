import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../ui/motion/motion.dart';

/// Opens [page] over the page [context] is in: as a card on a phone, along a
/// shared axis on a desktop, where FlClash only fades.
Future<T?> pushPage<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(
      context.isMobileView
          ? CardPageRoute(builder: (_) => page)
          : SharedAxisRoute(builder: (_) => page),
    );

/// Opens [page] over everything but the window's title bar.
Future<T?> pushFullPage<T>(BuildContext context, Widget page) =>
    Navigator.of(context, rootNavigator: true).push<T>(
      context.isMobileView
          ? CardPageRoute(builder: (_) => page)
          : SharedAxisRoute(builder: (_) => page, distance: 56),
    );

class SharedAxisRoute<T> extends PageRoute<T> {
  SharedAxisRoute({required this.builder, this.distance = 40, super.settings});

  final WidgetBuilder builder;
  final double distance;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 380);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 300);

  /// A page's first build may take a while, which must not swallow the start.
  @override
  AnimationController createAnimationController() => AnimationController(
    duration: transitionDuration,
    reverseDuration: reverseTransitionDuration,
    debugLabel: debugLabel,
    vsync: SteadyTickers(navigator!),
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: KeyboardInsetHold(child: builder(context)),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => SharedAxis(
    animation: animation,
    secondaryAnimation: secondaryAnimation,
    distance: distance,
    child: child,
  );
}

/// In from the end while [animation] runs, off toward the start while
/// [secondaryAnimation] does. Both read the raw animation, so a route turned
/// around midway goes back the way it came.
class SharedAxis extends StatelessWidget {
  const SharedAxis({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    this.distance = 40,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final double distance;
  final Widget child;

  static const _in = Interval(0.12, 0.7, curve: Curves.easeOut);
  static const _out = Interval(0, 0.45, curve: Curves.easeIn);

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([animation, secondaryAnimation]),
    builder: (context, child) {
      final come = animation.value;
      final go = secondaryAnimation.value;
      final travel =
          distance * (1 - Easing.emphasizedDecelerate.transform(come)) -
          distance * 0.6 * Curves.easeInOutCubic.transform(go);
      return Opacity(
        opacity: _in.transform(come) * (1 - _out.transform(go)),
        child: Transform.translate(offset: Offset(travel, 0), child: child),
      );
    },
    child: child,
  );
}
