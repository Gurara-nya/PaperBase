import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/settings.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import 'ambient.dart';
import 'shell.dart';
import 'theme.dart';
import 'ui_strings.dart';
import 'window.dart';

class Application extends ConsumerStatefulWidget {
  const Application({super.key});

  @override
  ConsumerState<Application> createState() => _ApplicationState();
}

class _ApplicationState extends ConsumerState<Application>
    with SingleTickerProviderStateMixin {
  /// Clear at 0, frosted at 1. The glass clouds over on the way.
  late final SpringValue _frost;

  static double _frostOf(GlassLook glass) => glass == GlassLook.frosted ? 1 : 0;

  @override
  void initState() {
    super.initState();
    unawaited(SystemNavigator.setFrameworkHandlesBack(true));
    if (defaultTargetPlatform == TargetPlatform.android) {
      // As it is anyway from Android 15 on.
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _frost = SpringValue(
      vsync: this,
      value: _frostOf(ref.read(settingsProvider).glass),
      spring: Springs.layout,
    );
    ref.listenManual(settingsProvider.select((state) => state.glass), (
      previous,
      glass,
    ) {
      if (glass == GlassLook.opaque) {
        // The glass fades over into the solid as it is.
        return;
      }
      if (previous == GlassLook.opaque ||
          WidgetsBinding
              .instance
              .platformDispatcher
              .accessibilityFeatures
              .disableAnimations) {
        _frost.jumpTo(_frostOf(glass));
      } else {
        _frost.target = _frostOf(glass);
      }
    });
  }

  @override
  void dispose() {
    _frost.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (themeMode, textScale, glass, lightGlass) = ref.watch(
      settingsProvider.select(
        (state) => (
          state.themeMode,
          state.textScale,
          state.glass,
          state.lightGlassShader,
        ),
      ),
    );
    return PrismApp(
      title: 'PaperBase',
      navigatorKey: rootNavigatorKey,
      debugShowCheckedModeBanner: false,
      // Android would else leave the app by the back key where only a tab has
      // pages to go back to.
      onNavigationNotification: (_) => true,
      themeMode: themeMode,
      theme: watchTheme(ref, Brightness.light),
      darkTheme: watchTheme(ref, Brightness.dark),
      locale: appLocale,
      supportedLocales: const [appLocale],
      localizationsDelegates: const [
        AppUiStrings.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      liquidGlass: glass == GlassLook.opaque
          ? null
          : (lightGlass
                ? LiquidGlassQuality.standard
                : LiquidGlassQuality.ultra),
      liquidGlassFrost: _frost,
      textScale: textScale,
      minTextScale: 0.8,
      maxTextScale: 1.4,
      stackedBanners: isDesktop,
      // Below the page's own bar, so that a message covers neither its title
      // nor its buttons.
      bannerTopInset: (isDesktop ? windowHeaderHeight : 0) + bannerBarClearance,
      onGenerateRoute: (settings) =>
          HomeRoute(settings: settings, builder: (_) => const HomeShell()),
      builder: (context, child) => _SystemBars(
        child: WindowKeeper(
          child: PageFrame(
            child: ListLeadingStyle(
              toneOf: glyphToneOf,
              child: Ambient(child: RepaintBoundary(child: child)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tells Android what stands under its bars, for it to draw what is in them
/// light on dark and dark on light.
class _SystemBars extends StatelessWidget {
  const _SystemBars({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return child;
    }
    final ink = Theme.of(context).brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark;
    // One goes back by a gesture from either side, or by a button.
    final gestures = MediaQuery.systemGestureInsetsOf(context);
    final hasButtons = gestures.left == 0 && gestures.right == 0;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      sized: false,
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: ink,
        systemNavigationBarIconBrightness: ink,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        // Pages run on under it, and shade what is there themselves.
        systemNavigationBarContrastEnforced: false,
      ),
      child: SystemButtons(
        height: hasButtons ? MediaQuery.paddingOf(context).bottom : 0,
        child: child,
      ),
    );
  }
}
