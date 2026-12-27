import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../pages/knowledge/knowledge_page.dart';
import '../pages/library/library_page.dart';
import '../pages/notes/notes_page.dart';
import '../pages/overview/overview_page.dart';
import '../pages/review/review_page.dart';
import '../pages/tools/tools_page.dart';
import '../state/state.dart';
import '../ui/ui.dart';
import '../widgets/tablet_navigation.dart';
import 'drop_import.dart';
import 'messages.dart';

const _maxRailWidth = 840.0;
const _leastPageWidth = 380.0;

/// The tabs with something over their own page; the dock makes room for it.
class _Stacked extends Notifier<Set<AppTab>> {
  @override
  Set<AppTab> build() => const {};

  void put(AppTab tab, {required bool stacked}) =>
      state = stacked ? {...state, tab} : ({...state}..remove(tab));
}

final _stackedProvider = NotifierProvider<_Stacked, Set<AppTab>>(_Stacked.new);

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  static final _navigators = {
    for (final tab in AppTab.values) tab: GlobalKey<NavigatorState>(),
  };

  /// Leaves the page pushed last in [tab], if there is one.
  static Future<void> back(AppTab tab) async =>
      _navigators[tab]!.currentState?.maybePop();

  /// Whether a page is pushed over [tab]'s own.
  static bool isStacked(AppTab tab) =>
      _navigators[tab]!.currentState?.canPop() ?? false;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  Timer? _exitWindow;

  @override
  void dispose() {
    _exitWindow?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mobile = ViewScope.isMobileOf(context);
    final navigators = HomeShell._navigators;
    ref.listen(navProvider, (_, _) => _exitWindow?.cancel());
    if (ModalRoute.isCurrentOf(context) == false) _exitWindow?.cancel();
    final width = ViewScope.sizeOf(context).width;
    final tab = ref.watch(navProvider);
    final page = SurfaceLevel.page.colorOf(context.colorScheme);
    final showDock =
        mobile &&
        !ref.watch(_stackedProvider.select((state) => state.contains(tab)));
    void select(int index) {
      final next = AppTab.primary[index];
      if (next == tab) {
        // Tapped again, a tab returns to its first page.
        navigators[tab]!.currentState?.popUntil((route) => route.isFirst);
      } else {
        ref.read(navProvider.notifier).to(next);
      }
    }

    return PopGuard(
      onPop: (context) async {
        final navigator = navigators[tab]!.currentState;
        if (navigator != null && await navigator.maybePop()) {
          return false;
        }
        if (!mounted || ref.read(navProvider) != tab) return false;
        final android = defaultTargetPlatform == TargetPlatform.android;
        if (android && tab == AppTab.library && letGo(ref)) return false;
        if (android &&
            tab == AppTab.knowledge &&
            ref.read(knowledgeTabProvider) != KnowledgeTab.search) {
          ref.read(knowledgeTabProvider.notifier).to(KnowledgeTab.search);
          return false;
        }
        if (tab != AppTab.overview) {
          ref.read(navProvider.notifier).to(AppTab.overview);
        } else if (android && !(_exitWindow?.isActive ?? false)) {
          _exitWindow = Timer(
            const Duration(seconds: 2),
            () => _exitWindow = null,
          );
          showMessage('再按一次返回，退到后台');
        } else {
          _exitWindow?.cancel();
          await SystemNavigator.pop();
        }
        // There is nothing below this page to show instead of it.
        return false;
      },
      child: ColoredBox(
        color: page,
        child: Row(
          children: [
            AnimatedVisibility.sidebar(
              visible: !mobile,
              child: _Sidebar(
                tab: tab,
                canExpand: width > _maxRailWidth,
                onSelected: select,
              ),
            ),
            Expanded(
              child: Roomy(
                least: math.min(width, _leastPageWidth),
                child: DropImport(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: MediaQuery.removePadding(
                          context: context,
                          removeLeft: !mobile,
                          // Keep the nested navigator's modal barrier local
                          // to the page so the sidebar remains accessible.
                          child: Semantics(
                            container: true,
                            child: PageStage(
                              index: tab.index,
                              itemCount: AppTab.values.length,
                              axis: mobile ? Axis.horizontal : Axis.vertical,
                              pageBuilder: (context, index, active) => _TabPage(
                                tab: AppTab.values[index],
                                active: active,
                                navigatorKey: navigators[AppTab.values[index]]!,
                              ),
                            ),
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        start: 0,
                        end: 0,
                        bottom: 0,
                        child: AnimatedVisibility.bottomNavigation(
                          visible: showDock,
                          child: BarItemPresence.held(
                            child: MediaQuery.removePadding(
                              context: context,
                              removeTop: true,
                              removeLeft: true,
                              removeRight: true,
                              child: NavigationDock(
                                destinations: [
                                  for (final tab in AppTab.primary)
                                    NavigationDockDestination(
                                      glyph: tab.glyph,
                                      label: tab.label,
                                    ),
                                ],
                                selectedIndex: tab.primaryIndex,
                                onSelected: select,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Sidebar extends ConsumerWidget {
  const _Sidebar({
    required this.tab,
    required this.canExpand,
    required this.onSelected,
  });

  final AppTab tab;
  final bool canExpand;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expanded = ref.watch(
      settingsProvider.select((state) => state.sidebarExpanded),
    );
    final tablet =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    void toggle() => ref
        .read(settingsProvider.notifier)
        .change(
          (state) => state.copyWith(sidebarExpanded: !state.sidebarExpanded),
        );
    return Surface(
      color: tablet
          ? SurfaceLevel.page.colorOf(context.colorScheme)
          : context.colorScheme.chromeSurface,
      shape: BorderDirectional(
        end: tablet ? BorderSide.none : Divider.createBorderSide(context),
      ),
      child: MediaQuery.removePadding(
        context: context,
        removeRight: true,
        child: tablet
            ? TabletNavigation(
                selected: tab.primaryIndex,
                expanded: canExpand && expanded,
                onSelected: onSelected,
                onToggle: canExpand ? toggle : null,
              )
            : NavigationSidebar(
                destinations: [
                  for (final tab in AppTab.primary)
                    SidebarDestination(glyph: tab.glyph, label: tab.label),
                ],
                selectedIndex: tab.primaryIndex,
                expanded: canExpand && expanded,
                onSelected: onSelected,
                onToggle: canExpand ? toggle : null,
                windowControls: Platform.isMacOS
                    ? const Size(78, 4)
                    : Size.zero,
              ),
      ),
    );
  }
}

class _TabPage extends ConsumerStatefulWidget {
  const _TabPage({
    required this.tab,
    required this.active,
    required this.navigatorKey,
  });

  final AppTab tab;
  final bool active;
  final GlobalKey<NavigatorState> navigatorKey;

  @override
  ConsumerState<_TabPage> createState() => _TabPageState();
}

class _TabPageState extends ConsumerState<_TabPage> {
  late final _observer = _StackObserver((stacked) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) {
          ref.read(_stackedProvider.notifier).put(widget.tab, stacked: stacked);
        }
      })
      // The last frame of what left may have been drawn already.
      ..ensureVisualUpdate();
  });

  late final Widget _page = switch (widget.tab) {
    AppTab.overview => const OverviewPage(),
    AppTab.library => const LibraryPage(),
    AppTab.knowledge => const KnowledgePage(),
    AppTab.notes => const NotesPage(),
    AppTab.review => const ReviewPage(),
    AppTab.tools => const ToolsPage(),
  };

  /// What had the keyboard when the tab was left, and has it again after.
  FocusNode? _held;

  @override
  void didUpdateWidget(_TabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active == widget.active) {
      return;
    }
    if (!widget.active) {
      final focus = FocusManager.instance.primaryFocus;
      final owner = focus?.context?.findAncestorStateOfType<_TabPageState>();
      _held = owner == this ? focus : null;
      return;
    }
    if (_held case final held?) {
      _held = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active && (held.context?.mounted ?? false)) {
          held.requestFocus();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PageActivityScope(
      isActive: widget.active,
      child: TickerMode(
        enabled: widget.active,
        child: ExcludeFocus(
          excluding: !widget.active,
          child: KeyboardInsetHold(
            child: BarredNavigator(
              key: widget.navigatorKey,
              barred: ViewScope.isMobileOf(context),
              observers: [_observer],
              pages: [
                RootPage(
                  child: _OverDock(child: PageFocusScope(child: _page)),
                ),
              ],
              onDidRemovePage: (_) {},
            ),
          ),
        ),
      ),
    );
  }
}

/// Leaves the dock its room at the foot of a tab's own page. A page pushed over
/// that one has the window to its foot, the dock being gone by then.
class _OverDock extends StatefulWidget {
  const _OverDock({required this.child});

  final Widget child;

  @override
  State<_OverDock> createState() => _OverDockState();
}

class _OverDockState extends State<_OverDock>
    with SingleTickerProviderStateMixin {
  late final _inset = SpringValue(
    vsync: this,
    value: _target,
    spring: Springs.size,
    epsilon: 0.1,
  );

  bool get _docked => ViewScope.isMobileOf(context);

  double get _target => _docked ? NavigationDock.insetOf(context) : 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context)) {
      _inset.target = _target;
    } else {
      _inset.jumpTo(_target);
    }
  }

  @override
  void dispose() {
    _inset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MediaQuery.removePadding(
    context: context,
    removeBottom: _docked,
    child: ValueListenableBuilder(
      valueListenable: _inset,
      builder: (context, inset, child) =>
          BottomInsetScope(inset: math.max(0, inset), child: child!),
      child: widget.child,
    ),
  );
}

class _StackObserver extends NavigatorObserver {
  _StackObserver(this.onChanged);

  final ValueChanged<bool> onChanged;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    // A sheet or a menu is in here only if it was opened beside a sidebar. The
    // dock would lie over it, were the window made narrow in the meantime.
    final stacked = topRoute.settings is! RootPage;
    if (stacked || previousTopRoute is! TransitionRoute) {
      onChanged(stacked);
      return;
    }
    // The dock comes back once the page over it has left.
    unawaited(
      previousTopRoute.completed.whenComplete(() {
        if (topRoute.isCurrent) {
          onChanged(false);
        }
      }),
    );
  }
}
