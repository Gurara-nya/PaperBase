import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' show rootNavigatorKey;

import '../pages/tools/shortcuts_page.dart';
import '../state/state.dart';
import 'import_flow.dart';
import 'routes.dart';
import 'window.dart';

/// The bar along the top of a Mac's screen. The one in MainMenu.xib stands in
/// for it until the app is up, and lends it the items the system answers to.
class AppMenuBar extends ConsumerStatefulWidget {
  const AppMenuBar({super.key, required this.onBack, required this.child});

  final VoidCallback onBack;
  final Widget child;

  @override
  ConsumerState<AppMenuBar> createState() => _AppMenuBarState();
}

class _AppMenuBarState extends ConsumerState<AppMenuBar> {
  static const _digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
  ];

  static const _cause = SelectionChangedCause.toolbar;
  static const _edits = <(String, LogicalKeyboardKey, Intent)>[
    ('撤销', LogicalKeyboardKey.keyZ, UndoTextIntent(_cause)),
    ('重做', LogicalKeyboardKey.keyZ, RedoTextIntent(_cause)),
    ('剪切', LogicalKeyboardKey.keyX, CopySelectionTextIntent.cut(_cause)),
    ('拷贝', LogicalKeyboardKey.keyC, CopySelectionTextIntent.copy),
    ('粘贴', LogicalKeyboardKey.keyV, PasteTextIntent(_cause)),
    ('全选', LogicalKeyboardKey.keyA, SelectAllTextIntent(_cause)),
  ];

  /// What the menus now shown were made for.
  List<Object>? _shown;
  bool _helping = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!mounted) {
      return;
    }
    Route<Object?>? top;
    rootNavigatorKey.currentState?.popUntil((route) {
      top = route;
      return true;
    });
    final focus = FocusManager.instance.primaryFocus?.context;
    final onTabs = top?.isFirst ?? true;
    // Anything else asks for an answer first.
    final onPage = onTabs || top is PageRoute;
    final edits = [
      for (final (_, _, intent) in _edits)
        focus != null &&
            focus.mounted &&
            Actions.maybeFind<Intent>(focus, intent: intent) != null,
    ];
    final next = [onTabs, onPage, _helping, ...edits];
    if (!listEquals(next, _shown)) {
      _shown = next;
      WidgetsBinding.instance.platformMenuDelegate.setMenus(
        _menus(onTabs: onTabs, onPage: onPage, edits: edits),
      );
    }
  }

  void _go(AppTab tab) => ref.read(navProvider.notifier).to(tab);

  void _edit(Intent intent) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null && focus.mounted) {
      Actions.maybeInvoke(focus, intent);
    }
  }

  Future<void> _help() async {
    _helping = true;
    await pushFullPage<void>(
      rootNavigatorKey.currentContext!,
      const ShortcutsPage(),
    );
    _helping = false;
    _refresh();
  }

  List<PlatformMenuItem> _menus({
    required bool onTabs,
    required bool onPage,
    required List<bool> edits,
  }) {
    PlatformMenuItem item(
      String label,
      VoidCallback action, {
      LogicalKeyboardKey? key,
      bool shift = false,
      required bool enabled,
    }) => PlatformMenuItem(
      label: label,
      shortcut: key == null
          ? null
          : SingleActivator(key, meta: true, shift: shift),
      onSelected: enabled ? action : null,
    );
    PlatformMenuItem group(List<PlatformMenuItem> members) =>
        PlatformMenuItemGroup(members: members);
    PlatformMenuItem system(PlatformProvidedMenuItemType type) =>
        PlatformProvidedMenuItem(type: type);
    final changes = [
      for (final (index, (label, key, intent)) in _edits.indexed)
        item(
          label,
          () => _edit(intent),
          key: key,
          shift: intent is RedoTextIntent,
          enabled: edits[index],
        ),
    ];
    return [
      PlatformMenu(
        label: 'PaperBase',
        menus: [
          group([
            system(PlatformProvidedMenuItemType.about),
            item(
              '设置…',
              () => _go(AppTab.tools),
              key: LogicalKeyboardKey.comma,
              enabled: onTabs,
            ),
          ]),
          group([system(PlatformProvidedMenuItemType.servicesSubmenu)]),
          group([
            system(PlatformProvidedMenuItemType.hide),
            system(PlatformProvidedMenuItemType.hideOtherApplications),
            system(PlatformProvidedMenuItemType.showAllApplications),
          ]),
          group([system(PlatformProvidedMenuItemType.quit)]),
        ],
      ),
      PlatformMenu(
        label: '文件',
        menus: [
          group([
            item(
              '导入论文…',
              () => unawaited(pickAndImport(ref)),
              key: LogicalKeyboardKey.keyO,
              enabled: onPage,
            ),
            item(
              '导入文件夹…',
              () => unawaited(pickFolderAndImport(ref)),
              key: LogicalKeyboardKey.keyO,
              shift: true,
              enabled: onPage,
            ),
          ]),
          group([
            // As one closes a document, not the app with it.
            if (onTabs)
              item(
                '关闭窗口',
                () => unawaited(ref.read(appWindowProvider)?.close()),
                key: LogicalKeyboardKey.keyW,
                enabled: true,
              )
            else
              item(
                '关闭',
                widget.onBack,
                key: LogicalKeyboardKey.keyW,
                enabled: onPage,
              ),
          ]),
        ],
      ),
      PlatformMenu(
        label: '编辑',
        menus: [group(changes.sublist(0, 2)), group(changes.sublist(2))],
      ),
      PlatformMenu(
        label: '显示',
        menus: [
          group([
            for (final (index, tab) in AppTab.primary.indexed)
              item(
                tab.label,
                () => _go(tab),
                key: _digits[index],
                enabled: onTabs,
              ),
          ]),
          group([
            item(
              '返回',
              widget.onBack,
              key: LogicalKeyboardKey.bracketLeft,
              enabled: onPage,
            ),
          ]),
          group([system(PlatformProvidedMenuItemType.toggleFullScreen)]),
        ],
      ),
      PlatformMenu(
        label: '窗口',
        menus: [
          group([
            system(PlatformProvidedMenuItemType.minimizeWindow),
            system(PlatformProvidedMenuItemType.zoomWindow),
          ]),
          group([system(PlatformProvidedMenuItemType.arrangeWindowsInFront)]),
        ],
      ),
      PlatformMenu(
        label: '帮助',
        menus: [
          item('快捷键', () => unawaited(_help()), enabled: onPage && !_helping),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<NavigationNotification>(
        onNotification: (_) {
          _refresh();
          return false;
        },
        child: widget.child,
      );
}
