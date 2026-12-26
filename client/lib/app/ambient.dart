import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:prism_ui/prism_ui.dart' show BannerLevel, rootNavigatorKey;

import '../data/store.dart';
import '../pages/library/library_page.dart' show letGo;
import '../state/state.dart';
import 'menu_bar.dart';
import 'messages.dart';
import 'shell.dart';
import 'window.dart';

/// What goes on whatever page is open: the keys that change pages, the
/// mouse's back button and the followed folders.
class Ambient extends ConsumerStatefulWidget {
  const Ambient({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<Ambient> createState() => _AmbientState();
}

class _AmbientState extends ConsumerState<Ambient> {
  static const _digits = [
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
  ];

  late final AppLifecycleListener _lifecycle;
  late final LibraryStore _store = ref.read(storeProvider);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
    FocusManager.instance.addLateKeyEventHandler(_handleUnusedKey);
    _store.trouble.addListener(_tellTrouble);
    _lifecycle = AppLifecycleListener(
      // Where the app may be ended without a word, as on a phone.
      onHide: () => unawaited(_store.flush()),
      // ⌘Q on a Mac ends the app past the closing of its window.
      onExitRequested: () async {
        final window = ref.read(appWindowProvider);
        return await (window?.leave() ?? mayLeave(_store))
            ? AppExitResponse.exit
            : AppExitResponse.cancel;
      },
    );
    final warning = _store.unread.isNotEmpty
        ? '${_store.unread.join('、')}.json 正被占用，读不出来。这次的改动不会保存，请稍后重新打开'
        : _store.missing != null
        ? '没有找到 ${_store.missing}，先打开了默认位置的文库'
        : '';
    if (warning.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => showMessage(warning, level: BannerLevel.warning),
      );
    }
  }

  void _tellTrouble() => _store.trouble.value == null
      ? showMessage('刚才没存下来的改动，现在存好了', level: BannerLevel.success)
      : showMessage(
          '改动存不下来：${whyNotWritten(_store)}。会接着试，先别关闭 PaperBase',
          level: BannerLevel.error,
        );

  @override
  void dispose() {
    _lifecycle.dispose();
    _store.trouble.removeListener(_tellTrouble);
    FocusManager.instance.removeLateKeyEventHandler(_handleUnusedKey);
    HardwareKeyboard.instance.removeHandler(_handleKey);
    super.dispose();
  }

  bool get _covered => rootNavigatorKey.currentState?.canPop() ?? false;

  void _back() {
    if (_covered) {
      unawaited(rootNavigatorKey.currentState?.maybePop());
    } else {
      unawaited(HomeShell.back(ref.read(navProvider)));
    }
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final main = mac ? keys.isMetaPressed : keys.isControlPressed;
    if (main && !keys.isShiftPressed && !keys.isAltPressed && !_covered) {
      final index = _digits.indexOf(event.logicalKey);
      if (index >= 0) {
        ref.read(navProvider.notifier).to(AppTab.primary[index]);
        return true;
      }
    }
    // On a Mac ⌥← goes back a word where one writes.
    if (mac
        ? main && event.logicalKey == LogicalKeyboardKey.bracketLeft
        : keys.isAltPressed &&
              !main &&
              event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _back();
      return true;
    }
    return false;
  }

  /// Escape ends writing and gives the keys back to what had them before. A
  /// field would keep it to itself, whether it has a use for it or not.
  KeyEventResult _handleFieldKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus;
    final context = focus?.context;
    if (context?.findAncestorWidgetOfExactType<EditableText>() == null ||
        (ModalRoute.of(context!)?.barrierDismissible ?? false)) {
      return KeyEventResult.ignored;
    }
    focus!.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    return KeyEventResult.handled;
  }

  /// Escape that no field, menu, search or selection wanted leaves a page
  /// pushed over a tab. A reader is left by its button only: one Escape too
  /// many should not close a paper.
  KeyEventResult _handleUnusedKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (_covered) {
      return KeyEventResult.ignored;
    }
    final tab = ref.read(navProvider);
    if (HomeShell.isStacked(tab)) {
      unawaited(HomeShell.back(tab));
    } else if (tab != AppTab.library || !letGo(ref)) {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    ref
      // Kept going by being listened to.
      ..listen(folderWatchProvider, (_, _) {})
      ..listen(notebookProvider.select((book) => book.conflicts), (
        before,
        count,
      ) {
        if (count > (before ?? 0)) {
          showMessage('另一台设备也改了这条笔记，本机的修改已另存为副本', level: BannerLevel.warning);
        }
      })
      ..listen(watchNewsProvider, (_, news) {
        if (news != null) {
          showMessage(
            '“${p.basename(news.folder)}”里有新论文，导入了 ${news.added} 篇',
            level: BannerLevel.success,
          );
        }
      });
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons & kBackMouseButton != 0) {
          _back();
        }
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onKeyEvent: _handleFieldKey,
        child: defaultTargetPlatform == TargetPlatform.macOS
            ? AppMenuBar(onBack: _back, child: widget.child)
            : widget.child,
      ),
    );
  }
}
