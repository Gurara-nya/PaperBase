// Ported from prism_ui 0.2.0 (https://pub.dev/packages/prism_ui), lib/context_menu.dart
// Copyright (C) chen08209 and contributors. Licensed under GPL-3.0; see /NOTICE.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

/// Opens a menu where [child] is right-clicked, or held by touch, or at its
/// bottom from the keyboard. A `ContextMenuRegion` cuts its menu off after
/// seven entries, which would hide the last ones a desktop has room for.
class MenuRegion extends StatefulWidget {
  const MenuRegion({super.key, required this.menuBuilder, required this.child});

  static const _maxVisibleItems = 12;

  /// Builds the entries only as the menu opens; none, no menu.
  final List<PopupMenuItem> Function(BuildContext context) menuBuilder;
  final Widget child;

  @override
  State<MenuRegion> createState() => _MenuRegionState();
}

class _MenuRegionState extends State<MenuRegion> {
  AnchoredPopupRoute<void>? _menu;

  @override
  void dispose() {
    final menu = _menu;
    if (menu != null) {
      // This runs while the tree unmounts, when nothing may pop.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (menu.isCurrent) {
          menu.navigator!.pop();
        }
      });
    }
    super.dispose();
  }

  void _open(Offset globalPosition, {bool avoid = false}) {
    final items = widget.menuBuilder(context);
    final navigator = overlayNavigatorOf(context);
    final navigatorBox = navigator.context.findRenderObject();
    final box = context.findRenderObject();
    if (items.isEmpty ||
        navigatorBox is! RenderBox ||
        box is! RenderBox ||
        !box.hasSize) {
      return;
    }
    final point = navigatorBox.globalToLocal(globalPosition);
    final area = MatrixUtils.transformRect(
      box.getTransformTo(navigatorBox),
      Offset.zero & box.size,
    );
    final menu = _menu = AnchoredPopupRoute<void>(
      barrierLabel: UiLocalizations.of(context).close,
      placement: PopupPlacement.belowPoint,
      elevated: ElevatedSurfaceTheme.isIn(context),
      anchorOf: () => point & Size.zero,
      avoid: avoid ? area : null,
      builder: (_) =>
          PopupMenu(items: items, maxVisibleItems: MenuRegion._maxVisibleItems),
    );
    unawaited(
      navigator.push(menu).whenComplete(() {
        if (identical(_menu, menu)) {
          _menu = null;
        }
      }),
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.contextMenu &&
        !(key == LogicalKeyboardKey.f10 &&
            HardwareKeyboard.instance.isShiftPressed)) {
      return KeyEventResult.ignored;
    }
    final box = context.findRenderObject();
    if (event is KeyDownEvent && box is RenderBox && box.hasSize) {
      _open(box.localToGlobal(box.size.bottomLeft(Offset.zero)), avoid: true);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _handleKey,
    child: RawGestureDetector(
      gestures: {
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              () => TapGestureRecognizer(debugOwner: this),
              (recognizer) =>
                  recognizer.onSecondaryTapUp = (details) =>
                      _open(details.globalPosition),
            ),
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                debugOwner: this,
                supportedDevices: const {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.stylus,
                },
              ),
              (recognizer) => recognizer.onLongPressStart = (details) {
                unawaited(Feedback.forLongPress(context));
                _open(details.globalPosition, avoid: true);
              },
            ),
      },
      child: widget.child,
    ),
  );
}
