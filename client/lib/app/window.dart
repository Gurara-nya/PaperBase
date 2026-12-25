import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nativeapi/nativeapi.dart' show DisplayManager;
import 'package:window_manager/window_manager.dart';

import '../data/settings.dart';
import '../data/store.dart';
import '../state/base.dart';
import '../ui/ui.dart';
import 'messages.dart';

final isDesktop =
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

const _defaultSize = Size(1280, 860);
const _minimumSize = Size(380, 560);
const _maxMobileWidth = 600.0;

@immutable
class CaptionState {
  const CaptionState({this.pinned = false, this.maximized = false});

  final bool pinned;
  final bool maximized;

  CaptionState copyWith({bool? pinned, bool? maximized}) => CaptionState(
    pinned: pinned ?? this.pinned,
    maximized: maximized ?? this.maximized,
  );
}

/// The app's one desktop window: where it was last time, its caption state
/// and a close that first finishes writing.
class AppWindow extends ValueNotifier<CaptionState> {
  AppWindow._(this._window) : super(const CaptionState());

  final Window _window;

  /// What is to be written before the window closes.
  LibraryStore? store;
  Timer? _geometryTimer;
  bool _closing = false;
  bool _closed = false;
  void Function(WindowGeometry geometry)? onGeometry;

  /// Null where the system gives the app no window of its own.
  static AppWindow? open([WindowGeometry? last]) {
    if (!isDesktop) {
      return null;
    }
    final window = WindowManager.instance.getCurrent();
    if (window == null) {
      return null;
    }
    window
      ..title = 'PaperBase'
      ..titleBarStyle = TitleBarStyle.hidden
      ..isWindowControlButtonsVisible = Platform.isMacOS
      ..minimumSize = _minimumSize.toNative();
    final size = last == null
        ? _defaultSize
        : Size(
            last.width.clamp(_minimumSize.width, 6000),
            last.height.clamp(_minimumSize.height, 4000),
          );
    window.setSize(size.toNative(), false);
    final place = switch (last) {
      WindowGeometry(:final left?, :final top?) => Offset(left, top),
      _ => null,
    };
    if (place != null && _inReach(place, size)) {
      window.position = place.toNative();
    } else {
      window.center();
    }
    if (last?.maximized ?? false) {
      window.maximize();
    }
    final app = AppWindow._(window)
      ..value = CaptionState(maximized: last?.maximized ?? false);
    window.addListener(app._handle);
    return app;
  }

  /// Whether a window there has enough of its bar on a screen to be taken hold
  /// of. The screen it was on last time may be gone.
  static bool _inReach(Offset place, Size size) {
    final bar = place & Size(size.width, 32);
    return DisplayManager.instance.getAll().any((display) {
      final seen = display.workArea.toRect().intersect(bar);
      return seen.width >= 120 && seen.height >= 16;
    });
  }

  void show() {
    _window
      ..show()
      ..focus();
  }

  void _handle(WindowEvent event) {
    switch (event) {
      case WindowMaximizedEvent():
        value = value.copyWith(maximized: true);
        _capture();
      case WindowRestoredEvent():
        value = value.copyWith(maximized: _window.isMaximized);
        _capture();
      case WindowMovedEvent() || WindowResizedEvent():
        _capture();
      case WindowCloseRequestedEvent(:final request):
        if (!_closed) {
          request.cancel();
          unawaited(close());
        }
      default:
    }
  }

  void _capture() {
    _geometryTimer?.cancel();
    _geometryTimer = Timer(const Duration(milliseconds: 250), () {
      if (_window.isMinimized || _window.isFullScreen) {
        return;
      }
      final maximized = _window.isMaximized;
      value = value.copyWith(maximized: maximized);
      final bounds = _window.bounds.toRect();
      onGeometry?.call(
        WindowGeometry(
          width: bounds.width,
          height: bounds.height,
          left: bounds.left,
          top: bounds.top,
          maximized: maximized,
        ),
      );
    });
  }

  void drag() => _window.startDragging();

  void minimize() => _window.minimize();

  void toggleMaximized() =>
      _window.isMaximized ? _window.unmaximize() : _window.maximize();

  void togglePinned() {
    final pinned = !value.pinned;
    _window.isAlwaysOnTop = pinned;
    value = value.copyWith(pinned: pinned);
  }

  Future<void> close() async {
    if (!_closed && await leave()) {
      _window.close();
    }
  }

  /// Whether the app may end now; from then on it does.
  Future<bool> leave() async {
    if (_closing) {
      return _closed;
    }
    _closing = true;
    _geometryTimer?.cancel();
    final store = this.store;
    _closed = store == null || await mayLeave(store);
    _closing = _closed;
    return _closed;
  }
}

/// Writes what [store] has yet to write, and where that fails asks whether to
/// go all the same.
Future<bool> mayLeave(LibraryStore store) async {
  final written = await store
      .flush()
      .then((_) => store.trouble.value == null)
      .timeout(const Duration(seconds: 5), onTimeout: () => false);
  final context = rootNavigatorKey.currentContext;
  if (written || context == null || !context.mounted) {
    return true;
  }
  return confirm(
    context,
    title: '还有改动没存下来',
    message: '${whyNotWritten(store)}。现在关闭，最近的改动会丢失。',
    action: '仍然关闭',
    destructive: true,
  );
}

final appWindowProvider = Provider<AppWindow?>((ref) => null);

/// Remembers where the window is.
class WindowKeeper extends ConsumerStatefulWidget {
  const WindowKeeper({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<WindowKeeper> createState() => _WindowKeeperState();
}

class _WindowKeeperState extends ConsumerState<WindowKeeper> {
  @override
  void initState() {
    super.initState();
    final window = ref.read(appWindowProvider);
    window?.onGeometry = (geometry) {
      final last = ref.read(settingsProvider).window;
      // Restored from maximized, it returns to the size it had before.
      final kept = geometry.maximized && last != null
          ? last.copyWith(maximized: true)
          : geometry;
      ref
          .read(settingsProvider.notifier)
          .change((state) => state.copyWith(window: kept));
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => window?.show());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The window's bar with [child] below it, which can tell from there how much
/// room it has.
class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => WindowHeaderLayout(
    child: RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) => ViewScope(
          size: constraints.biggest,
          isMobile: constraints.maxWidth <= _maxMobileWidth,
          child: child,
        ),
      ),
    ),
  );
}

// Below: the bar FlClash (https://github.com/chen08209/FlClash) draws in place
// of the title bar, lib/manager/window_manager.dart, on the window_manager
// package. Copyright (C) chen08209 and contributors. Licensed under GPL-3.0;
// see /NOTICE.

double get windowHeaderHeight => Platform.isMacOS ? 28 : 32;

const _captionButtonWidth = 46.0;

class WindowHeaderLayout extends ConsumerWidget {
  const WindowHeaderLayout({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final window = ref.watch(appWindowProvider);
    if (window == null) {
      return child;
    }
    return Overlay.wrap(
      child: Stack(
        children: [
          Positioned.fill(top: windowHeaderHeight, child: child),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: windowHeaderHeight,
            child: _WindowHeader(window: window),
          ),
        ],
      ),
    );
  }
}

class _WindowHeader extends StatelessWidget {
  const _WindowHeader({required this.window});

  final AppWindow window;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Surface(
      color: colorScheme.surface,
      shape: Border(bottom: Divider.createBorderSide(context)),
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onPanStart: (_) => window.drag(),
              onDoubleTap: window.toggleMaximized,
              child: ColoredBox(color: colorScheme.chromeSurface),
            ),
          ),
          if (!Platform.isMacOS)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              child: _CaptionButtons(window: window),
            ),
        ],
      ),
    );
  }
}

class _CaptionButtons extends StatelessWidget {
  const _CaptionButtons({required this.window});

  final AppWindow window;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final size = Size(_captionButtonWidth, windowHeaderHeight);
    return ButtonTheme(
      data: ButtonThemeData(
        icon: ButtonStyle(
          tapTargetSize: TapTargetSize.shrinkWrap,
          minimumSize: size,
          maximumSize: size,
          padding: EdgeInsets.zero,
          shape: AppShape.none,
          foregroundColor: WidgetStatePropertyAll(colorScheme.onSurface),
          overlayColor: WidgetStateProperty.fromMap({
            WidgetState.pressed: colorScheme.onSurfaceVariant.opacity10,
            WidgetState.hovered: colorScheme.onSurfaceVariant.withValues(
              alpha: 0.08,
            ),
            WidgetState.focused: colorScheme.onSurfaceVariant.opacity10,
          }),
          pressLook: PressLook.none,
        ),
      ),
      child: ValueListenableBuilder(
        valueListenable: window,
        builder: (context, state, _) => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: IconButton(
                tooltip: state.pinned ? '取消置顶' : '窗口置顶',
                style: const ButtonStyle(
                  shape: AppShape.circle,
                  minimumSize: Size.zero,
                  maximumSize: Size.infinite,
                  iconSize: 16,
                ),
                onPressed: window.togglePinned,
                icon: AnimatedGlyph(glyph: AppGlyphs.pin, filled: state.pinned),
              ),
            ),
            IconButton(
              tooltip: '最小化',
              onPressed: window.minimize,
              icon: const CaptionIcon(CaptionGlyph.minimize),
            ),
            MaximizeButtonArea(
              child: IconButton(
                tooltip: state.maximized ? '还原' : '最大化',
                onPressed: window.toggleMaximized,
                icon: AnimatedSwitcher(
                  duration: midDuration,
                  child: CaptionIcon(
                    key: ValueKey(state.maximized),
                    state.maximized
                        ? CaptionGlyph.restore
                        : CaptionGlyph.maximize,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭',
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => _active(states) ? colorScheme.error : null,
                ),
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => _active(states) ? colorScheme.onError : null,
                ),
                overlayColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.pressed)
                      ? colorScheme.onError.opacity12
                      : Colors.transparent,
                ),
              ),
              onPressed: () => unawaited(window.close()),
              icon: const CaptionIcon(CaptionGlyph.close),
            ),
          ],
        ),
      ),
    );
  }

  static bool _active(Set<WidgetState> states) =>
      states.contains(WidgetState.hovered) ||
      states.contains(WidgetState.pressed);
}
