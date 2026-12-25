import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// The room Android's three buttons take at the window's foot, none where one
/// goes back by a gesture. They stand right on the app.
class SystemButtons extends InheritedWidget {
  const SystemButtons({super.key, required this.height, required super.child});

  final double height;

  static double heightOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SystemButtons>()?.height ?? 0;

  @override
  bool updateShouldNotify(SystemButtons oldWidget) =>
      height != oldWidget.height;
}

/// Shades what passes under the [SystemButtons] at the foot of [child]. Left
/// to Android, the shade keeps the color the window had when it was made.
class FootShade extends StatelessWidget {
  const FootShade({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return child;
    }
    final height = SystemButtons.heightOf(context);
    final page = SurfaceLevel.page.colorOf(context.colorScheme);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (height > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: height,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, 0.3, 1],
                    colors: [
                      for (final alpha in const [0.0, 0.8, 0.92])
                        page.withValues(alpha: alpha),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
